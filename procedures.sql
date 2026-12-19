SET search_path TO cinemamax;


-- 1.	Проверка перед продажей билета. Перед продажей билета проверить: есть ли свободные места в зале, не превышает ли возраст зрителя возрастной рейтинг фильма, и нет ли у зрителя активных бронирований на этот сеанс. Вывести "можно продать" или причину отказа.
CREATE OR REPLACE FUNCTION check_ticket_sale(
    p_session_id INTEGER,
    p_viewer_id INTEGER,
    p_seat_id INTEGER DEFAULT NULL,
    p_sale_time TIMESTAMP DEFAULT localtimestamp,
    p_exclude_ticket INTEGER DEFAULT NULL
)
RETURNS TEXT AS $$
DECLARE
    v_session     sessions%ROWTYPE;
    v_seats_count INTEGER;
    v_taken       INTEGER;
    v_age_rating  SMALLINT;
    v_title       VARCHAR(200);
    v_birth_date  DATE;
    v_age         INTEGER;
    v_row         SMALLINT;
    v_seat        SMALLINT;
    v_reasons     TEXT[] := '{}';
BEGIN
    SELECT * INTO v_session FROM sessions WHERE session_id = p_session_id;
    IF NOT FOUND THEN
        RETURN 'нельзя продать: сеанс ' || p_session_id || ' не найден';
    END IF;

    IF v_session.status = 'cancelled' THEN
        v_reasons := v_reasons || 'сеанс отменен'::TEXT;
    ELSIF v_session.start_time <= p_sale_time THEN
        v_reasons := v_reasons || 'сеанс уже начался'::TEXT;
    END IF;

    SELECT h.seats_count INTO v_seats_count FROM halls h WHERE h.hall_id = v_session.hall_id;

    SELECT count(*) INTO v_taken
      FROM tickets
     WHERE session_id = p_session_id
       AND ticket_id IS DISTINCT FROM p_exclude_ticket
       AND status <> 'cancelled';

    IF v_taken >= v_seats_count THEN
        v_reasons := v_reasons || 'в зале нет свободных мест'::TEXT;
    END IF;

    IF p_seat_id IS NOT NULL THEN
        SELECT row_number, seat_number INTO v_row, v_seat
          FROM seats
         WHERE seat_id = p_seat_id
           AND hall_id = v_session.hall_id;

        IF NOT FOUND THEN
            v_reasons := v_reasons || 'место не относится к залу сеанса'::TEXT;
        ELSIF EXISTS (
            SELECT 1
              FROM tickets
             WHERE session_id = p_session_id
               AND ticket_id IS DISTINCT FROM p_exclude_ticket
               AND seat_id = p_seat_id
               AND status <> 'cancelled'
        ) THEN
            v_reasons := v_reasons || format('место (ряд %s, место %s) уже занято', v_row, v_seat);
        END IF;
    END IF;

    IF p_viewer_id IS NULL AND EXISTS (
        SELECT FROM films WHERE film_id = v_session.film_id AND age_rating > 0
    ) THEN
        v_reasons := v_reasons || 'для проверки возраста укажите зрителя'::TEXT;
    ELSIF p_viewer_id IS NOT NULL THEN
        SELECT birth_date INTO v_birth_date FROM viewers WHERE viewer_id = p_viewer_id;

        IF NOT FOUND THEN
            v_reasons := v_reasons || ('зритель ' || p_viewer_id || ' не найден');
        ELSE
            SELECT f.age_rating, f.title INTO v_age_rating, v_title
              FROM films f
             WHERE f.film_id = v_session.film_id;

            v_age := extract(YEAR FROM age(v_session.start_time::DATE, v_birth_date))::INTEGER;

            IF v_age < v_age_rating THEN
                v_reasons := v_reasons || format(
                    'зрителю %s лет, а фильм "%s" имеет рейтинг %s+', v_age, v_title, v_age_rating
                );
            END IF;

            IF EXISTS (
                SELECT 1
                  FROM tickets
                 WHERE session_id = p_session_id
                   AND ticket_id IS DISTINCT FROM p_exclude_ticket
                   AND viewer_id = p_viewer_id
                   AND status = 'booked'
            ) THEN
                v_reasons := v_reasons || 'у зрителя уже есть активная бронь на этот сеанс'::TEXT;
            END IF;
        END IF;
    END IF;

    IF cardinality(v_reasons) = 0 THEN
        RETURN 'можно продать';
    END IF;

    RETURN 'нельзя продать: ' || array_to_string(v_reasons, '; ');
END;
$$ LANGUAGE plpgsql SET search_path = cinemamax, pg_temp;


-- Вердикт проверки перед продажей билета
CREATE OR REPLACE PROCEDURE check_before_ticket_sale(
    p_session_id INTEGER,
    p_viewer_id INTEGER,
    p_seat_id INTEGER DEFAULT NULL
)
AS $$
BEGIN
    RAISE NOTICE '%', check_ticket_sale(p_session_id, p_viewer_id, p_seat_id);
END;
$$ LANGUAGE plpgsql SET search_path = cinemamax, pg_temp;


-- При импорте истории сохраняются исходные цены и даты платежей.
CREATE OR REPLACE FUNCTION check_live_ticket() RETURNS TRIGGER LANGUAGE plpgsql SET search_path = cinemamax, pg_temp AS $$
BEGIN
    IF TG_OP = 'INSERT' AND NEW.status <> 'cancelled' THEN
        IF EXISTS (
            SELECT FROM sessions
            WHERE session_id = NEW.session_id AND (start_time <= localtimestamp OR status <> 'scheduled')
        ) THEN
            RAISE EXCEPTION 'Продажа доступна только на предстоящие сеансы';
        END IF;
        IF NEW.price IS DISTINCT FROM (
            SELECT round(s.base_price * t.price_coef, 2)
            FROM sessions s CROSS JOIN ticket_types t
            WHERE s.session_id = NEW.session_id AND t.ticket_type_id = NEW.ticket_type_id
        ) THEN
            RAISE EXCEPTION 'Цена билета не соответствует тарифу сеанса';
        END IF;
    END IF;

    IF NEW.status = 'paid' AND (TG_OP = 'INSERT' OR OLD.status = 'booked') THEN
        NEW.paid_at := localtimestamp;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tickets_live ON tickets;
CREATE TRIGGER tickets_live BEFORE INSERT OR UPDATE OF status ON tickets
    FOR EACH ROW EXECUTE FUNCTION check_live_ticket();

CREATE OR REPLACE FUNCTION trg_check_ticket_sale()
RETURNS TRIGGER AS $$
DECLARE
    v_verdict TEXT;
    v_start TIMESTAMP;
    v_status session_status_enum;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW IS NOT DISTINCT FROM OLD THEN RETURN NEW; END IF;
        IF OLD.status IN ('used','cancelled') OR NEW.ticket_id <> OLD.ticket_id
           OR NEW.created_at <> OLD.created_at THEN
            RAISE EXCEPTION 'Нельзя менять закрытый билет, его номер или дату создания';
        END IF;
        IF OLD.status = 'paid' AND (
            NEW.status NOT IN ('used','cancelled') OR
            (to_jsonb(NEW) - 'status') IS DISTINCT FROM (to_jsonb(OLD) - 'status')
        ) THEN
            RAISE EXCEPTION 'Оплаченный билет можно только использовать или отменить';
        END IF;
        IF OLD.status = 'booked' AND
           (NEW.price, NEW.session_id, NEW.ticket_type_id) IS DISTINCT FROM
           (OLD.price, OLD.session_id, OLD.ticket_type_id) THEN
            RAISE EXCEPTION 'Цена, сеанс и тариф брони зафиксированы. Для изменения оформите новую бронь';
        END IF;
        IF OLD.status = 'booked' AND NEW.status = 'used' THEN
            RAISE EXCEPTION 'Сначала оплатите бронь';
        END IF;
    END IF;

    SELECT start_time, status INTO STRICT v_start, v_status
    FROM sessions WHERE session_id = NEW.session_id FOR SHARE;
    PERFORM FROM seats WHERE seat_id = NEW.seat_id FOR SHARE;

    IF NEW.status = 'cancelled' THEN
        IF (TG_OP = 'UPDATE' AND (to_jsonb(NEW) - 'status') IS DISTINCT FROM (to_jsonb(OLD) - 'status'))
           OR (TG_OP = 'INSERT' AND NEW.payment_method = 'points') THEN
            RAISE EXCEPTION 'Отмену нельзя совмещать с изменением реквизитов или оплатой';
        END IF;
        RETURN NEW;
    END IF;
    IF NEW.created_at > localtimestamp OR NEW.paid_at > localtimestamp
       OR NEW.paid_at < NEW.created_at OR NEW.paid_at >= v_start
       OR (NEW.status = 'booked' AND (NEW.payment_method IS NOT NULL OR NEW.paid_at IS NOT NULL)) THEN
        RAISE EXCEPTION 'Некорректная дата или состояние оплаты';
    END IF;
    IF NEW.status = 'used' THEN
        IF v_status = 'cancelled' OR v_start > localtimestamp THEN
            RAISE EXCEPTION 'Сеанс отменён или ещё не начался';
        END IF;
        IF TG_OP = 'UPDATE' THEN RETURN NEW; END IF;
    END IF;
    IF TG_OP = 'UPDATE' AND v_status <> 'scheduled' THEN
        RAISE EXCEPTION 'Сеанс недоступен для продажи';
    END IF;
    v_verdict := check_ticket_sale(
        NEW.session_id, NEW.viewer_id, NEW.seat_id,
        CASE WHEN TG_OP = 'UPDATE' THEN localtimestamp ELSE NEW.created_at END,
        CASE WHEN TG_OP = 'UPDATE' THEN OLD.ticket_id END
    );
    IF v_verdict <> 'можно продать' THEN
        RAISE EXCEPTION '%', v_verdict;
    END IF;
    IF NEW.payment_method = 'points' THEN
        NEW.points_spent := ceil(NEW.price / 10);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = cinemamax, pg_temp;

DROP TRIGGER IF EXISTS tickets_check_sale ON tickets;
CREATE TRIGGER tickets_check_sale BEFORE INSERT OR UPDATE ON tickets
    FOR EACH ROW EXECUTE FUNCTION trg_check_ticket_sale();


-- 2.	Автоматическое управление расписанием. Процедура анализирует продажи билетов за последние 7 дней и автоматически корректирует расписание: добавляет сеансы популярных фильмов, убирает сеансы непопулярных, меняет залы для оптимизации заполняемости.

CREATE OR REPLACE FUNCTION hall_is_free(
    p_hall_id INTEGER,
    p_start TIMESTAMP,
    p_duration_min INTEGER,
    p_exclude_session INTEGER DEFAULT NULL
)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT FROM halls WHERE hall_id = p_hall_id AND opens_at <= p_start::time
    ) AND NOT EXISTS (
        SELECT 1
          FROM sessions s
          JOIN films f ON f.film_id = s.film_id
         WHERE s.hall_id = p_hall_id
           AND s.status <> 'cancelled'
           AND s.session_id IS DISTINCT FROM p_exclude_session
           AND s.start_time < p_start + make_interval(mins => p_duration_min + 15)
           AND p_start < s.start_time + make_interval(mins => f.duration_min + 15)
    );
$$ LANGUAGE sql SET search_path = cinemamax, pg_temp;

-- Цена сеанса в зале на заданное время: средняя цена сеансов этого зала за 28 дней,
-- начинавшихся не дальше 2 часов от нужного времени, в такой же день (будни или вечер
-- пятницы и выходные). Если таких нет - средняя цена зала в близкое время, затем средняя
-- цена зала. Округление до 10 руб. Используется при добавлении и при переносе сеанса.
CREATE OR REPLACE FUNCTION session_price(
    p_hall_id INTEGER,
    p_start TIMESTAMP,
    p_exclude_session INTEGER DEFAULT NULL
)
RETURNS NUMERIC AS $$
    WITH candidates AS (
        SELECT
            s.base_price,
            s.start_time >= localtimestamp - INTERVAL '28 days' AND s.start_time < localtimestamp
            AND (extract(ISODOW FROM s.start_time) IN (6, 7)
                 OR (extract(ISODOW FROM s.start_time) = 5 AND s.start_time::TIME >= '17:00'))
              = (extract(ISODOW FROM p_start) IN (6, 7)
                 OR (extract(ISODOW FROM p_start) = 5 AND p_start::TIME >= '17:00')) AS same_kind,
            abs(extract(EPOCH FROM s.start_time::TIME - p_start::TIME)) <= 2 * 3600 AS near_time
        FROM sessions s
        WHERE s.hall_id = p_hall_id
          AND s.session_id IS DISTINCT FROM p_exclude_session
    )
    SELECT round(coalesce(
        avg(base_price) FILTER (WHERE same_kind AND near_time),
        avg(base_price) FILTER (WHERE near_time),
        avg(base_price)
    ) / 10) * 10
    FROM candidates;
$$ LANGUAGE sql STABLE SET search_path = cinemamax, pg_temp;

DROP PROCEDURE IF EXISTS update_schedule(NUMERIC, NUMERIC, INTEGER, INTEGER);
DROP PROCEDURE IF EXISTS update_schedule(NUMERIC, NUMERIC, INTEGER, INTEGER, NUMERIC);

CREATE OR REPLACE PROCEDURE update_schedule(
    p_high NUMERIC DEFAULT 0.8,
    p_low NUMERIC DEFAULT 0.3,
    p_days INTEGER DEFAULT 7,
    p_max_per_day INTEGER DEFAULT 4,
    p_min_sessions INTEGER DEFAULT 3
)
AS $$
DECLARE
    v_now        TIMESTAMP := localtimestamp;
    v_until      TIMESTAMP := current_date + p_days + 1;
    r            RECORD;
    v_hall_id    INTEGER;
    v_start      TIMESTAMP;
    v_price      NUMERIC(8, 2);
    v_new_id     INTEGER;
    v_day        DATE;
    v_finished   INTEGER;
    v_cancelled  INTEGER := 0;
    v_moved      INTEGER := 0;
    v_added      INTEGER := 0;
BEGIN
    UPDATE sessions
       SET status = 'finished'
     WHERE status = 'scheduled'
       AND start_time + make_interval(mins => film_duration_min) <= v_now;
    GET DIAGNOSTICS v_finished = ROW_COUNT;

    -- Статистика по фильмам в прокате за последние 7 дней
    IF to_regclass('pg_temp.tmp_film_stats') IS NOT NULL THEN
        DROP TABLE tmp_film_stats;
    END IF;

    CREATE TEMP TABLE tmp_film_stats AS
    SELECT sl.film_id,
           count(*)                                    AS sessions_count,
           sum(sl.sold)::NUMERIC / sum(sl.seats_count) AS avg_load
      FROM (
            SELECT s.session_id,
                   s.film_id,
                   h.seats_count,
                   count(t.ticket_id) AS sold
              FROM sessions s
              JOIN halls h ON h.hall_id = s.hall_id
              LEFT JOIN tickets t
                     ON t.session_id = s.session_id
                    AND t.status IN ('paid', 'used')
             WHERE s.status <> 'cancelled'
               AND s.start_time >= v_now - INTERVAL '7 days'
               AND s.start_time < v_now
             GROUP BY s.session_id, s.film_id, h.seats_count
           ) sl
     WHERE EXISTS (
            SELECT 1
              FROM sessions s2
             WHERE s2.film_id = sl.film_id
               AND s2.status = 'scheduled'
               AND s2.start_time >= v_now
               AND s2.start_time < v_until
           )
     GROUP BY sl.film_id
    HAVING count(*) >= p_min_sessions;

    FOR r IN
        SELECT f.title, fs.avg_load, fs.sessions_count
          FROM tmp_film_stats fs
          JOIN films f ON f.film_id = fs.film_id
         WHERE fs.avg_load >= p_high OR fs.avg_load <= p_low
         ORDER BY fs.avg_load DESC
    LOOP
        RAISE NOTICE '% "%": заполняемость за 7 дней % (сеансов: %)',
            CASE WHEN r.avg_load >= p_high THEN 'Популярный' ELSE 'Непопулярный' END,
            r.title, round(r.avg_load * 100, 1) || '%', r.sessions_count;
    END LOOP;

    -- Отмена сеансов непопулярных фильмов
    FOR r IN
        SELECT x.session_id, x.film_id, x.hall_id, x.start_time, x.title, x.avg_load
          FROM (
                SELECT s.session_id, s.film_id, s.hall_id, s.start_time, f.title, fs.avg_load,
                       row_number() OVER (
                           PARTITION BY s.film_id, s.start_time::DATE ORDER BY s.start_time
                       ) AS rn
                  FROM sessions s
                  JOIN films f           ON f.film_id = s.film_id
                  JOIN tmp_film_stats fs ON fs.film_id = s.film_id
                 WHERE fs.avg_load <= p_low
                   AND s.status = 'scheduled'
                   AND s.start_time >= v_now
                   AND s.start_time < v_until
               ) x
         WHERE x.rn > 1
           AND NOT EXISTS (
                SELECT 1 FROM tickets t
                 WHERE t.session_id = x.session_id
                   AND t.status <> 'cancelled'
           )
         ORDER BY x.start_time
    LOOP
        UPDATE sessions SET status = 'cancelled' WHERE session_id = r.session_id;

        INSERT INTO schedule_log (action, session_id, film_id, old_hall_id, reason)
        VALUES ('cancel', r.session_id, r.film_id, r.hall_id,
                format('заполняемость за 7 дней %s%%', round(r.avg_load * 100, 1)));

        RAISE NOTICE 'Отменен сеанс % "%" (%)', r.session_id, r.title, to_char(r.start_time, 'DD.MM HH24:MI');
        v_cancelled := v_cancelled + 1;
    END LOOP;

    -- Перенос сеансов в более подходящий зал
    FOR r IN
        SELECT s.session_id, s.film_id, s.hall_id, s.start_time, s.base_price, f.title, f.duration_min,
               h.seats_count, h.screen_type, fs.avg_load
          FROM sessions s
          JOIN films f           ON f.film_id = s.film_id
          JOIN halls h           ON h.hall_id = s.hall_id
          JOIN tmp_film_stats fs ON fs.film_id = s.film_id
         WHERE (fs.avg_load >= p_high OR fs.avg_load <= p_low)
           AND s.status = 'scheduled'
           AND s.start_time >= v_now
           AND s.start_time < v_until
           AND NOT EXISTS (
                SELECT 1 FROM tickets t
                 WHERE t.session_id = s.session_id
                   AND t.status <> 'cancelled'
           )
         ORDER BY s.start_time
    LOOP
        v_hall_id := NULL;

        IF r.avg_load >= p_high THEN
            SELECT h2.hall_id INTO v_hall_id
              FROM halls h2
             WHERE h2.screen_type = r.screen_type
               AND h2.seats_count > r.seats_count
               AND hall_is_free(h2.hall_id, r.start_time, r.duration_min, r.session_id)
             ORDER BY h2.seats_count DESC
             LIMIT 1;
        ELSE
            SELECT h2.hall_id INTO v_hall_id
              FROM halls h2
             WHERE h2.screen_type = r.screen_type
               AND h2.seats_count < r.seats_count
               AND h2.seats_count >= ceil(r.avg_load * r.seats_count)
               AND hall_is_free(h2.hall_id, r.start_time, r.duration_min, r.session_id)
             ORDER BY h2.seats_count
             LIMIT 1;
        END IF;

        IF v_hall_id IS NOT NULL THEN
            -- В новом зале действует его цена для этого времени
            v_price := coalesce(session_price(v_hall_id, r.start_time, r.session_id), r.base_price);

            UPDATE sessions
               SET hall_id = v_hall_id,
                   base_price = v_price
             WHERE session_id = r.session_id;

            INSERT INTO schedule_log (action, session_id, film_id, old_hall_id, new_hall_id, reason)
            VALUES ('move_hall', r.session_id, r.film_id, r.hall_id, v_hall_id,
                    format('заполняемость за 7 дней %s%%, цена %s -> %s',
                           round(r.avg_load * 100, 1), r.base_price, v_price));

            RAISE NOTICE 'Сеанс % "%" (%) перенесен из зала % в зал %, цена % -> %',
                r.session_id, r.title, to_char(r.start_time, 'DD.MM HH24:MI'),
                (SELECT hall_number FROM halls WHERE hall_id = r.hall_id),
                (SELECT hall_number FROM halls WHERE hall_id = v_hall_id),
                r.base_price, v_price;
            v_moved := v_moved + 1;
        END IF;
    END LOOP;

    -- Дополнительные сеансы популярных фильмов
    FOR r IN
        SELECT fs.film_id, fs.avg_load, f.title, f.duration_min
          FROM tmp_film_stats fs
          JOIN films f ON f.film_id = fs.film_id
         WHERE fs.avg_load >= p_high
         ORDER BY fs.avg_load DESC
    LOOP
        FOR i IN 1..p_days LOOP
            v_day := current_date + i;

            -- Не больше одного добавленного сеанса фильма в день: повторный запуск ничего не добавит
            CONTINUE WHEN EXISTS (
                SELECT 1
                  FROM schedule_log l
                  JOIN sessions s ON s.session_id = l.session_id
                 WHERE l.action = 'add'
                   AND s.film_id = r.film_id
                   AND s.status = 'scheduled'
                   AND s.start_time::DATE = v_day
            );

            CONTINUE WHEN (
                SELECT count(*)
                  FROM sessions
                 WHERE film_id = r.film_id
                   AND status = 'scheduled'
                   AND start_time::DATE = v_day
            ) >= p_max_per_day;

            -- Слоты с 10:00 до 23:00 через 10 минут; выбираем самый большой зал и время ближе к 19:00
            v_hall_id := NULL;
            SELECT h.hall_id, slot INTO v_hall_id, v_start
              FROM halls h
             CROSS JOIN generate_series(
                       v_day + TIME '10:00', v_day + TIME '23:00', INTERVAL '10 minutes'
                   ) AS slot
             WHERE hall_is_free(h.hall_id, slot, r.duration_min)
             ORDER BY h.seats_count DESC,
                      abs(extract(EPOCH FROM slot::TIME - TIME '19:00'))
             LIMIT 1;

            CONTINUE WHEN v_hall_id IS NULL;

            v_price := session_price(v_hall_id, v_start);

            CONTINUE WHEN v_price IS NULL;

            INSERT INTO sessions (film_id, hall_id, start_time, base_price)
            VALUES (r.film_id, v_hall_id, v_start, v_price)
            RETURNING session_id INTO v_new_id;

            INSERT INTO schedule_log (action, session_id, film_id, new_hall_id, reason)
            VALUES ('add', v_new_id, r.film_id, v_hall_id,
                    format('заполняемость за 7 дней %s%%', round(r.avg_load * 100, 1)));

            RAISE NOTICE 'Добавлен сеанс % "%" (%) в зал %, цена %',
                v_new_id, r.title, to_char(v_start, 'DD.MM HH24:MI'),
                (SELECT hall_number FROM halls WHERE hall_id = v_hall_id), v_price;
            v_added := v_added + 1;
        END LOOP;
    END LOOP;

    DROP TABLE tmp_film_stats;

    RAISE NOTICE 'Итого: завершено %, отменено %, перенесено %, добавлено %',
        v_finished, v_cancelled, v_moved, v_added;
END;
$$ LANGUAGE plpgsql SET search_path = cinemamax, pg_temp;
