-- Для отдельной учебной базы после data.sql. Все изменения таблиц откатываются.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path TO cinemamax;
SET LOCAL plpgsql.check_asserts = on;

DO $$
BEGIN
    ASSERT NOT EXISTS (
        SELECT FROM tickets t JOIN sessions s USING (session_id)
        JOIN films f USING (film_id) LEFT JOIN viewers v USING (viewer_id)
        WHERE (f.age_rating > 0 AND v.viewer_id IS NULL)
            OR extract(YEAR FROM age(s.start_time::date, v.birth_date)) < f.age_rating
            OR t.created_at < v.registered_at
    ), 'Возраст или дата регистрации';
    ASSERT NOT EXISTS (
        SELECT FROM (
            SELECT s.start_time, lag(s.start_time + make_interval(mins => s.film_duration_min))
                OVER (PARTITION BY t.viewer_id ORDER BY s.start_time) AS previous_end
            FROM tickets t JOIN sessions s USING (session_id)
            WHERE t.viewer_id IS NOT NULL AND t.status = 'used'
        ) visits WHERE previous_end > start_time
    ), 'Пересечение посещений';
    ASSERT NOT EXISTS (
        SELECT FROM (
            SELECT created_at, sum(points) OVER (PARTITION BY viewer_id ORDER BY created_at, transaction_id) AS balance
            FROM loyalty_transactions
        ) ledger WHERE balance < 0 OR created_at > localtimestamp
    ), 'Нарушена хронология баллов';
    ASSERT NOT EXISTS (
        SELECT FROM viewers v LEFT JOIN loyalty_transactions l USING (viewer_id)
        GROUP BY v.viewer_id HAVING v.loyalty_points <> coalesce(sum(l.points), 0)
    ), 'Баланс не совпадает с историей';
    ASSERT NOT EXISTS (
        SELECT FROM tickets t WHERE t.payment_method = 'points'
        AND NOT EXISTS (SELECT FROM loyalty_transactions l WHERE l.ticket_id = t.ticket_id
            AND l.operation = 'redemption' AND l.points = -ceil(t.price / 10))
    ), 'Билет оплачен без списания';
    ASSERT NOT EXISTS (
        SELECT FROM tickets t JOIN sessions s USING (session_id) JOIN seats st USING (seat_id)
        WHERE t.status <> 'cancelled' AND (s.status = 'cancelled' OR s.hall_id <> st.hall_id)
    ), 'Сеанс отменён или место в другом зале';
    ASSERT NOT EXISTS (
        SELECT FROM reviews r JOIN tickets t USING (ticket_id) JOIN sessions s USING (session_id)
        WHERE r.created_at < s.start_time + make_interval(mins => s.film_duration_min)
           OR r.viewer_id IS DISTINCT FROM t.viewer_id OR r.film_id <> s.film_id OR t.status <> 'used'
    ), 'Отзыв без просмотра';
END;
$$;

DO $$
DECLARE
    adult int;
    child int;
    film int;
    room int;
    late_hall int;
    daytime_show int;
    seat int;
    screening int;
    ticket int;
    past_ticket int;
    payment_time timestamp;
    duration int;
BEGIN
    INSERT INTO viewers(full_name, birth_date, registered_at)
    VALUES ('Взрослый', current_date - interval '30 years', localtimestamp - interval '7 days') RETURNING viewer_id INTO adult;
    INSERT INTO viewers(full_name, birth_date) VALUES ('Ребёнок', current_date - interval '10 years') RETURNING viewer_id INTO child;
    SELECT film_id, duration_min INTO STRICT film, duration FROM films WHERE age_rating = 18 ORDER BY film_id LIMIT 1;
    SELECT hall_id, seat_id INTO STRICT room, seat FROM seats ORDER BY seat_id LIMIT 1;
    -- Малый зал 7 открывается в 16:00
    SELECT hall_id INTO STRICT late_hall FROM halls WHERE hall_number = 7;
    ASSERT NOT hall_is_free(late_hall, current_date + 45 + time '15:59', duration);
    ASSERT hall_is_free(late_hall, current_date + 45 + time '16:00', duration);
    -- Ночной сеанс после полуночи относится к вечеру предыдущего дня и разрешен
    ASSERT hall_is_open(late_hall, current_date + 46 + time '00:30');
    ASSERT hall_is_open(late_hall, current_date + 46 + time '05:59');
    ASSERT NOT hall_is_open(late_hall, current_date + 46 + time '06:00');
    ASSERT NOT hall_is_open(late_hall, current_date + 46 + time '10:00');
    INSERT INTO sessions(film_id, hall_id, start_time, base_price)
    VALUES (film, late_hall, current_date + 46 + time '00:30', 400);
    BEGIN
        INSERT INTO sessions(film_id, hall_id, start_time, base_price)
        VALUES (film, late_hall, current_date + 45 + time '15:59', 400);
        ASSERT false, 'Сеанс до открытия зала';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%до открытия зала%';
    END;
    INSERT INTO sessions(film_id, hall_id, start_time, base_price)
    VALUES (film, late_hall, current_date + 45 + time '16:00', 400);
    INSERT INTO sessions(film_id, hall_id, start_time, base_price)
        VALUES (film, room, current_date + 45, 400) RETURNING session_id INTO screening;
    -- Дневной сеанс нельзя перенести в зал, который открывается в 16:00
    INSERT INTO sessions(film_id, hall_id, start_time, base_price)
        VALUES (film, room, current_date + 45 + time '10:00', 400) RETURNING session_id INTO daytime_show;
    BEGIN
        UPDATE sessions SET hall_id = late_hall WHERE session_id = daytime_show;
        ASSERT false, 'Перенос в закрытый зал';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%до открытия зала%';
    END;
    DELETE FROM sessions WHERE session_id = daytime_show;
    ASSERT check_ticket_sale(screening, NULL, seat) <> 'можно продать';
    ASSERT check_ticket_sale(screening, child, seat) <> 'можно продать';
    ASSERT check_ticket_sale(screening, adult, seat) = 'можно продать';
    BEGIN
        INSERT INTO sessions(film_id, hall_id, start_time, base_price)
        VALUES (film, room, current_date + 45 + make_interval(mins => duration + 14), 400);
        ASSERT false, 'Не учтена уборка';
    EXCEPTION WHEN exclusion_violation THEN NULL;
    END;
    INSERT INTO sessions(film_id, hall_id, start_time, base_price)
    VALUES (film, room, current_date + 45 + make_interval(mins => duration + 15), 400);
    BEGIN
        UPDATE films SET duration_min = duration_min + 1 WHERE film_id = film;
        ASSERT false, 'Изменение длительности вызвало пересечение';
    EXCEPTION WHEN exclusion_violation THEN NULL;
    END;

    BEGIN
        INSERT INTO tickets(session_id, seat_id, viewer_id, ticket_type_id, sales_channel, price, status, payment_method)
        VALUES (screening, seat, adult, 1, 'online', 10, 'paid', 'card');
        ASSERT false, 'Подмена цены при прямой продаже';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%не соответствует тарифу%';
    END;
    INSERT INTO tickets(session_id, seat_id, viewer_id, ticket_type_id, sales_channel, price, created_at)
        VALUES (screening, seat, adult, 1, 'online', 400, localtimestamp - interval '4 days') RETURNING ticket_id INTO ticket;
    BEGIN
        UPDATE tickets SET price = 10 WHERE ticket_id = ticket;
        ASSERT false, 'Подмена цены до оплаты';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%зафиксированы%';
    END;
    BEGIN
        UPDATE tickets SET viewer_id = child, status = 'paid', paid_at = now(), payment_method = 'card' WHERE ticket_id = ticket;
        ASSERT false, 'Продажа ребёнку на 18+';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%рейтинг 18+%';
    END;
    BEGIN
        UPDATE sessions SET hall_id = (SELECT hall_id FROM halls WHERE hall_number = 2)
        WHERE session_id = screening;
        ASSERT false, 'Смена зала с бронью';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%действующие билеты%';
    END;
    BEGIN
        UPDATE sessions SET status = 'cancelled' WHERE session_id = screening;
        ASSERT false, 'Отмена сеанса с бронью';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%действующие билеты%';
    END;
    BEGIN
        UPDATE tickets SET status = 'paid', paid_at = now(), payment_method = 'points' WHERE ticket_id = ticket;
        ASSERT false, 'Разрешена покупка без баллов';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    INSERT INTO loyalty_transactions(viewer_id, operation, points, created_at)
    VALUES (adult, 'correction', 50, localtimestamp - interval '1 day');
    BEGIN
        UPDATE tickets SET price = 10, status = 'paid', payment_method = 'points' WHERE ticket_id = ticket;
        ASSERT false, 'Подмена цены при оплате брони';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%зафиксированы%';
    END;
    BEGIN
        INSERT INTO loyalty_transactions(viewer_id, operation, points, created_at)
        VALUES (adult, 'correction', -40, localtimestamp - interval '2 days');
        ASSERT false, 'Списание до начисления';
    EXCEPTION WHEN check_violation THEN ASSERT SQLERRM LIKE '%На дату операции%';
    END;
    -- Для существующей брони сохраняем согласованную цену даже при изменении тарифа.
    UPDATE sessions SET base_price = 500 WHERE session_id = screening;
    UPDATE tickets SET status = 'paid', paid_at = localtimestamp - interval '2 days', payment_method = 'points'
    WHERE ticket_id = ticket;
    ASSERT (SELECT paid_at = localtimestamp AND points_spent = 40 AND price = 400 FROM tickets WHERE ticket_id = ticket);
    ASSERT (SELECT created_at = localtimestamp AND points = -40 FROM loyalty_transactions
            WHERE ticket_id = ticket AND operation = 'redemption');
    ASSERT (SELECT loyalty_points = 10 FROM viewers WHERE viewer_id = adult);
    BEGIN
        UPDATE tickets SET viewer_id = child WHERE ticket_id = ticket;
        ASSERT false, 'Подмена зрителя после оплаты';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%Оплаченный билет%';
    END;
    BEGIN
        UPDATE tickets SET status = 'used' WHERE ticket_id = ticket;
        ASSERT false, 'Билет использован до сеанса';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%не начался%';
    END;
    UPDATE tickets SET status = 'cancelled' WHERE ticket_id = ticket;
    ASSERT (SELECT loyalty_points = 50 FROM viewers WHERE viewer_id = adult);
    -- Прямая продажа по льготному тарифу, время платежа задаёт сервер.
    INSERT INTO tickets(session_id, seat_id, viewer_id, ticket_type_id, sales_channel, price, status, payment_method)
    SELECT screening, seat, adult, ticket_type_id, 'online', 400, 'paid', 'card'
    FROM ticket_types WHERE code = 'discount' RETURNING paid_at INTO STRICT payment_time;
    ASSERT payment_time = localtimestamp;
    UPDATE tickets SET status = 'cancelled' WHERE session_id = screening AND status = 'paid';
    UPDATE sessions SET status = 'cancelled' WHERE session_id = screening;
    BEGIN
        UPDATE tickets SET status = 'paid' WHERE ticket_id = ticket;
        ASSERT false, 'Повторное открытие отменённого билета';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%закрытый билет%';
    END;
    BEGIN
        INSERT INTO reviews(viewer_id, film_id, ticket_id, rating) VALUES (adult, film, ticket, 10);
        ASSERT false, 'Отзыв без просмотра';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%использованный билет%';
    END;
    BEGIN
        INSERT INTO tickets(session_id, seat_id, viewer_id, ticket_type_id, sales_channel, price)
        VALUES (screening, seat, adult, 1, 'online', 400);
        ASSERT false, 'Продажа на отменённый сеанс';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%сеанс отменен%';
    END;
    SELECT t.ticket_id INTO STRICT past_ticket FROM tickets t JOIN sessions s USING (session_id)
    WHERE t.status = 'paid' AND s.status = 'finished' AND t.viewer_id IS NOT NULL AND t.price >= 100 LIMIT 1;
    UPDATE tickets SET status = 'used' WHERE ticket_id = past_ticket;
    UPDATE tickets SET status = 'used' WHERE ticket_id = past_ticket;
    ASSERT (SELECT count(*) = 1 FROM loyalty_transactions WHERE ticket_id = past_ticket AND operation = 'accrual');
    BEGIN
        DELETE FROM loyalty_transactions WHERE ticket_id = past_ticket AND operation = 'accrual';
        ASSERT false, 'Удаление операции';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%только для добавления%';
    END;
END;
$$;

CALL update_schedule();
DO $$ BEGIN
    ASSERT NOT EXISTS (
        SELECT FROM sessions s JOIN halls h USING (hall_id)
        WHERE s.status <> 'cancelled' AND NOT hall_is_open(s.hall_id, s.start_time)
    ), 'Сеанс вне часов работы после изменения расписания';
END $$;
ROLLBACK;

-- Процедура управления расписанием.
BEGIN;
SET LOCAL search_path TO cinemamax;
SET LOCAL plpgsql.check_asserts = on;
SET LOCAL client_min_messages = warning;

-- Фильмы, сошедшие с проката к моменту запуска: у них нет будущих сеансов
CREATE TEMP TABLE off_screen ON COMMIT DROP AS
SELECT f.film_id FROM films f
WHERE NOT EXISTS (
    SELECT FROM sessions s WHERE s.film_id = f.film_id AND s.status = 'scheduled' AND s.start_time >= localtimestamp
);

CALL update_schedule();

DO $$
DECLARE
    first_run bigint;
BEGIN
    -- Демонстрационные данные позволяют показать все три действия
    ASSERT EXISTS (SELECT FROM schedule_log WHERE action = 'cancel'), 'Нет отмены сеансов';
    ASSERT EXISTS (SELECT FROM schedule_log WHERE action = 'move_hall'), 'Нет переноса сеансов';
    ASSERT EXISTS (SELECT FROM schedule_log WHERE action = 'add'), 'Нет добавления сеансов';
    ASSERT NOT EXISTS (
        SELECT FROM schedule_log l JOIN sessions s USING (session_id)
        WHERE l.action = 'add' AND s.film_id IN (SELECT film_id FROM off_screen)
    ), 'Добавлен сеанс фильма, который уже не в прокате';
    -- Цена добавленного или перенесенного сеанса - как у сеансов этого зала в похожее время
    ASSERT NOT EXISTS (
        SELECT FROM schedule_log l JOIN sessions s USING (session_id)
        WHERE l.action IN ('add', 'move_hall') AND s.base_price NOT BETWEEN (
            SELECT min(s2.base_price) FROM sessions s2
            WHERE s2.hall_id = s.hall_id AND s2.session_id <> s.session_id
              AND abs(extract(EPOCH FROM s2.start_time::time - s.start_time::time)) <= 2 * 3600
        ) AND (
            SELECT max(s2.base_price) FROM sessions s2
            WHERE s2.hall_id = s.hall_id AND s2.session_id <> s.session_id
              AND abs(extract(EPOCH FROM s2.start_time::time - s.start_time::time)) <= 2 * 3600
        )
    ), 'Цена сеанса не соответствует залу и времени';
    ASSERT NOT EXISTS (
        SELECT FROM schedule_log l JOIN halls h ON h.hall_id = l.old_hall_id
        JOIN halls h2 ON h2.hall_id = l.new_hall_id
        WHERE l.action = 'move_hall' AND h.screen_type <> h2.screen_type
    ), 'Сеанс перенесен в зал другого формата';

    -- Повторный запуск ничего не меняет
    SELECT count(*) INTO first_run FROM schedule_log;
    CALL update_schedule();
    ASSERT (SELECT count(*) FROM schedule_log) = first_run, 'Повторный запуск изменил расписание';
END;
$$;
ROLLBACK;

-- Контрольная задача. У меньшего зала выше цена, оба фильма помещаются в любой зал.
BEGIN;
SET LOCAL search_path TO cinemamax;
SET LOCAL plpgsql.check_asserts = on;
TRUNCATE sessions, films, halls CASCADE;
INSERT INTO halls(hall_number, seats_count, sound_system)
VALUES (101, 6, 'A'), (102, 10, 'B');
INSERT INTO seats(hall_id, row_number, seat_number)
SELECT hall_id, 1, n FROM halls CROSS JOIN LATERAL generate_series(1, seats_count) AS n;
INSERT INTO films(title, genre_id, duration_min, age_rating, premiere_date)
VALUES ('A', 1, 90, 0, current_date - 30), ('B', 1, 90, 0, current_date - 30);
INSERT INTO sessions(film_id, hall_id, start_time, base_price)
SELECT f.film_id, h.hall_id, current_date + 2 + time '10:00', 100
FROM films f JOIN halls h ON (f.title = 'A') = (h.hall_number = 101);
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM v_optimal_schedule), 'Прогноз без истории';
END $$;
INSERT INTO sessions(film_id, hall_id, start_time, base_price, status)
SELECT film_id, hall_id, current_date - 2 + time '10:00', 100, 'finished' FROM sessions;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM v_optimal_schedule), 'Прогноз при нулевых продажах';
END $$;
ALTER TABLE tickets DISABLE TRIGGER tickets_live;
INSERT INTO tickets(session_id, seat_id, ticket_type_id, status, sales_channel, payment_method, price, created_at, paid_at)
SELECT s.session_id, st.seat_id, 1, 'used', 'box_office', 'cash',
       CASE WHEN h.hall_number = 101 THEN 500 ELSE 100 END,
       s.start_time - interval '30 minutes', s.start_time - interval '29 minutes'
FROM sessions s JOIN halls h USING (hall_id) JOIN seats st USING (hall_id)
WHERE s.status = 'finished' AND st.seat_number <= h.seats_count / 2;
ALTER TABLE tickets ENABLE TRIGGER tickets_live;
DO $$ BEGIN
    ASSERT (SELECT count(*) = 2 AND bool_and((title = 'B') = (hall_number = 101))
            FROM v_optimal_schedule), 'Фильм с большим спросом должен попасть в более дорогой зал';
END $$;
ROLLBACK;
