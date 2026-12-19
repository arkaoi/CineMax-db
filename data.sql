-- Загрузка данных
-- Данные генерируются относительно текущей даты: 35 дней истории и 7 дней расписания вперед,
-- поэтому запросы "за неделю", "за 30 дней" всегда возвращают результат.
-- Скрипт можно запускать повторно: перед загрузкой все таблицы очищаются.
-- Запускать после procedures.sql: триггер проверки продажи проверяет каждый билет.

SET search_path TO cinemamax;

TRUNCATE
    bar_order_items, bar_orders, products, product_categories,
    loyalty_transactions, reviews, tickets, ticket_types, viewers,
    schedule_log, sessions, films, genres, seats, halls
RESTART IDENTITY CASCADE;

-- Фиксируем начальное значение генератора. Результат зависит от времени и порядка обработки строк.
SELECT setseed(0.42);


-- Залы
-- Типы экранов из задания: обычный, IMAX, 4DX. Залы отличаются вместимостью и ценой.
-- attractiveness - насколько формат зала привлекает зрителей (IMAX чуть популярнее)
CREATE TEMP TABLE tmp_hall_params (
    hall_number    INTEGER,
    rows_count     INTEGER,
    seats_in_row   INTEGER,
    screen_type    screen_type_enum,
    sound_system   VARCHAR(50),
    base_price     NUMERIC,
    attractiveness NUMERIC
);

INSERT INTO tmp_hall_params VALUES
    (1, 10, 12, 'IMAX', 'Dolby Atmos', 500, 1.15),
    (2, 5, 10, '4DX', 'DTS:X', 550, 1.0),
    (3, 10, 10, 'standard', 'Dolby Atmos', 320, 1.0),
    (4, 8, 10, 'standard', 'Dolby Digital 7.1', 300, 1.0),
    (5, 7, 10, 'standard', 'Dolby Digital 7.1', 300, 1.0),
    (6, 6, 10, 'standard', 'Dolby Digital 5.1', 280, 1.0),
    (7, 4, 7, 'standard', 'Dolby Digital 5.1', 260, 1.0);

-- Малый зал 7 работает только по вечерам: открывается в 16:00 (ночные сеансы после полуночи
-- допускаются, см. hall_is_open). Остальные залы открыты весь рабочий день, с 06:00.
INSERT INTO halls (hall_number, seats_count, screen_type, sound_system, opens_at)
SELECT
    hall_number,
    rows_count * seats_in_row AS seats_count,
    screen_type,
    sound_system,
    CASE WHEN hall_number = 7 THEN TIME '16:00' ELSE TIME '06:00' END AS opens_at
FROM tmp_hall_params
ORDER BY hall_number;

INSERT INTO seats (hall_id, row_number, seat_number)
SELECT
    h.hall_id,
    r.r,
    s.s
FROM halls AS h
INNER JOIN tmp_hall_params AS hp ON h.hall_number = hp.hall_number
CROSS JOIN LATERAL generate_series(1, hp.rows_count) AS r (r)
CROSS JOIN LATERAL generate_series(1, hp.seats_in_row) AS s (s)
ORDER BY h.hall_id, r.r, s.s;


-- Жанры
INSERT INTO genres (name) VALUES
    ('Драма'), ('Комедия'), ('Боевик'), ('Триллер'), ('Ужасы'), ('Фантастика'),
    ('Мультфильм'), ('Приключения'), ('Мелодрама'), ('Семейный'), ('Детектив'), ('Документальный');


-- Фильмы
-- popularity - спрос (0..1), quality - средняя оценка зрителей,
-- premiere - смещение премьеры от сегодняшнего дня, run_days - сколько дней фильм в прокате.
-- Эти параметры нужны только для генерации и в базе не хранятся.
CREATE TEMP TABLE tmp_film_params (
    title        VARCHAR(200),
    genre        VARCHAR(50),
    duration_min INTEGER,
    age_rating   INTEGER,
    popularity   NUMERIC,
    quality      NUMERIC,
    premiere     INTEGER,
    run_days     INTEGER
);

INSERT INTO tmp_film_params VALUES
    ('Звездный десант: Возвращение', 'Фантастика', 142, 12, 1.00, 7.8, -20, 45),
    ('Последний рубеж', 'Боевик', 128, 16, 0.20, 3.6, -38, 80),
    ('Тайна старого маяка', 'Детектив', 112, 12, 0.60, 7.2, -30, 40),
    ('Пингвины в городе', 'Мультфильм', 88, 0, 0.80, 7.5, -25, 40),
    ('Холодное сердце тайги', 'Приключения', 118, 6, 0.55, 6.8, -45, 35),
    ('Шепот в темноте', 'Ужасы', 97, 18, 0.70, 6.1, -15, 35),
    ('Любовь по расписанию', 'Мелодрама', 105, 16, 0.50, 6.4, -28, 30),
    ('Код доступа', 'Триллер', 124, 16, 0.75, 7.9, -10, 40),
    ('Большая перемена 2', 'Комедия', 99, 12, 0.65, 5.9, -33, 35),
    ('Дорога домой', 'Драма', 131, 16, 0.35, 8.4, -40, 35),
    ('Космический кот', 'Мультфильм', 85, 0, 0.70, 6.9, -5, 40),
    ('Операция "Буря"', 'Боевик', 136, 18, 0.60, 5.2, -42, 40),
    ('Неспящие', 'Ужасы', 101, 18, 0.55, 4.1, -12, 30),
    ('Семейный уикенд', 'Семейный', 96, 6, 0.45, 6.3, -22, 30),
    ('Пустошь', 'Фантастика', 155, 16, 0.85, 8.1, -3, 45),
    ('Город теней', 'Детектив', 117, 16, 0.50, 7.0, -50, 40),
    ('Белый шум', 'Триллер', 109, 18, 0.45, 6.6, -35, 30),
    ('Сказки леса', 'Мультфильм', 78, 0, 0.50, 7.1, -55, 45),
    ('Высокое напряжение', 'Боевик', 121, 16, 0.70, 6.5, -8, 35),
    ('Время перемен', 'Драма', 140, 12, 0.30, 7.7, -46, 30),
    ('Смешные люди', 'Комедия', 94, 16, 0.60, 5.5, -18, 30),
    ('Глубина', 'Ужасы', 103, 18, 0.65, 6.0, 2, 30),
    ('Северное сияние', 'Мелодрама', 112, 12, 0.40, 6.2, -6, 30),
    ('Робот Тим', 'Мультфильм', 91, 6, 0.75, 7.3, -14, 40),
    ('Охотники за сокровищами', 'Приключения', 127, 12, 0.70, 6.7, -26, 35),
    ('Архив', 'Детектив', 108, 16, 0.35, 5.8, -60, 40),
    ('Вершина мира', 'Документальный', 92, 0, 0.25, 8.0, -30, 25),
    ('Ночной рейс', 'Триллер', 115, 16, 0.55, 6.9, -2, 35),
    ('Друзья навсегда', 'Комедия', 102, 6, 0.55, 6.4, -9, 30),
    ('Пламя', 'Драма', 119, 18, 0.30, 7.4, -24, 25),
    ('Галактический патруль', 'Фантастика', 133, 12, 0.60, 5.4, -44, 35),
    ('Полярный экспресс: новое путешествие', 'Семейный', 98, 0, 0.65, 7.0, -4, 40),
    ('Проклятие поместья', 'Ужасы', 106, 18, 0.50, 5.0, -36, 25),
    ('Мастер дзюдо', 'Боевик', 111, 12, 0.45, 6.1, -30, 25),
    ('Письма из прошлого', 'Мелодрама', 107, 16, 0.35, 6.8, -40, 30),
    ('Дикая природа России', 'Документальный', 85, 0, 0.20, 8.2, -15, 25),
    ('Шахматист', 'Драма', 126, 12, 0.40, 8.0, -11, 30),
    ('Лабиринт', 'Триллер', 113, 18, 0.50, 6.3, -20, 30),
    ('Новогодний переполох', 'Комедия', 96, 6, 0.90, 6.6, 0, 30),
    ('Звери на каникулах', 'Мультфильм', 82, 0, 0.60, 6.5, -33, 30);

-- schedule_weight - во сколько раз чаще фильм ставят в расписание (договор с прокатчиком).
-- "Последний рубеж" прокатчик обязал показывать часто, хотя зрители его не любят:
-- он долго в прокате с низким рейтингом и много сеансов у него почти пустые.
ALTER TABLE tmp_film_params ADD COLUMN schedule_weight NUMERIC DEFAULT 1;
UPDATE tmp_film_params
SET schedule_weight = 6
WHERE title = 'Последний рубеж';

INSERT INTO films (title, genre_id, duration_min, age_rating, premiere_date)
SELECT
    fp.title,
    g.genre_id,
    fp.duration_min,
    fp.age_rating,
    current_date + fp.premiere AS premiere_date
FROM tmp_film_params AS fp
INNER JOIN genres AS g ON fp.genre = g.name;


-- Сеансы
-- 5 слотов в день с шагом 3 ч 10 мин (самый длинный фильм + уборка помещаются в слот).
-- В будни утром и днем часть обычных залов простаивает.
-- Цена зависит от зала, времени и дня недели (пятница вечером и выходные дороже).
-- Фильм в слот выбирается случайно среди фильмов в прокате, с весом по популярности и новизне.
CREATE TEMP TABLE tmp_slots (
    slot_no    INTEGER,
    slot_time  TIME,
    demand     NUMERIC,
    price_coef NUMERIC
);

INSERT INTO tmp_slots VALUES
    (1, '10:00', 0.45, 0.70),
    (2, '13:10', 0.60, 0.85),
    (3, '16:20', 0.80, 1.00),
    (4, '19:30', 1.00, 1.20),
    (5, '22:40', 0.75, 1.10);

INSERT INTO sessions (film_id, hall_id, start_time, base_price, status)
WITH slot_grid AS (
    SELECT
        h.hall_id,
        hp.base_price,
        sl.price_coef,
        current_date + d.d AS show_date,
        current_date + d.d + sl.slot_time AS start_time
    FROM halls AS h
    INNER JOIN tmp_hall_params AS hp ON h.hall_number = hp.hall_number
    CROSS JOIN generate_series(-35, 7) AS d (d)
    CROSS JOIN tmp_slots AS sl
    WHERE
        hall_is_open(h.hall_id, current_date + d.d + sl.slot_time)
        -- в будни утром и днем часть обычных залов не работает
        AND NOT (
            hp.screen_type = 'standard'
            AND sl.slot_no <= 2
            AND extract(ISODOW FROM current_date + d.d) <= 5
            AND random() < 0.35
        )
),

candidates AS (
    SELECT
        sg.hall_id,
        sg.start_time,
        sg.base_price,
        sg.price_coef,
        f.film_id,
        power(
            random(),
            1.0 / (
                power(fp.popularity, 1.5)
                * fp.schedule_weight
                * greatest(0.6, least(1.2, 1.2 - 0.012 * (sg.show_date - f.premiere_date)))
            )
        ) AS pick_key
    FROM slot_grid AS sg
    INNER JOIN films AS f
        ON
            sg.show_date >= f.premiere_date
            AND sg.show_date < f.premiere_date + (SELECT fp2.run_days FROM tmp_film_params AS fp2
WHERE fp2.title = f.title)
    INNER JOIN tmp_film_params AS fp ON f.title = fp.title
),

picked AS (
    SELECT DISTINCT ON (hall_id, start_time)
        hall_id,
        start_time,
        film_id,
        base_price,
        price_coef
    FROM candidates
    ORDER BY hall_id ASC, start_time ASC, pick_key DESC
)

SELECT
    film_id,
    hall_id,
    start_time,
    round(
        base_price * price_coef
        * CASE
            WHEN extract(ISODOW FROM start_time) IN (6, 7) THEN 1.15
            WHEN extract(ISODOW FROM start_time) = 5 AND start_time::TIME >= '17:00' THEN 1.15
            ELSE 1.0
        END / 10
    ) * 10 AS base_price,
    CASE WHEN start_time + make_interval(mins => (SELECT f.duration_min FROM films f WHERE f.film_id = picked.film_id))
              <= localtimestamp THEN 'finished' ELSE 'scheduled' END::session_status_enum AS status
FROM picked
ORDER BY start_time, hall_id;

-- Несколько прошедших сеансов были отменены (технические причины)
UPDATE sessions
SET status = 'cancelled'
WHERE session_id IN (
    SELECT session_id
    FROM sessions
    WHERE status = 'finished'
    ORDER BY random()
    LIMIT 15
);


-- Зрители
-- Возрастная структура: дети, подростки, молодежь, взрослые, старшее поколение
INSERT INTO viewers (full_name, birth_date, phone, email, registered_at)
WITH names AS (
    SELECT
        i,
        i % 2 = 0 AS is_female,
        random() AS r_age,
        random() AS r_year,
        random() AS r_reg,
        random() AS r_mail
    FROM generate_series(1, 500) AS i
)

SELECT
    CASE
        WHEN is_female THEN
            (ARRAY[
                'Иванова', 'Смирнова', 'Кузнецова', 'Попова', 'Васильева', 'Петрова', 'Соколова',
                'Михайлова', 'Новикова', 'Федорова', 'Морозова', 'Волкова', 'Алексеева', 'Лебедева',
                'Семенова', 'Егорова', 'Павлова', 'Козлова', 'Степанова', 'Николаева'
            ])[1 + (i * 7) % 20]
            || ' '
            || (ARRAY[
                'Анна', 'Мария', 'Елена', 'Ольга', 'Наталья', 'Екатерина', 'Татьяна', 'Ирина',
                'Светлана', 'Юлия', 'Анастасия', 'Дарья', 'Полина', 'Алина', 'Виктория'
            ])[1 + (i * 11) % 15]
        ELSE
            (ARRAY[
                'Иванов', 'Смирнов', 'Кузнецов', 'Попов', 'Васильев', 'Петров', 'Соколов',
                'Михайлов', 'Новиков', 'Федоров', 'Морозов', 'Волков', 'Алексеев', 'Лебедев',
                'Семенов', 'Егоров', 'Павлов', 'Козлов', 'Степанов', 'Николаев'
            ])[1 + (i * 7) % 20]
            || ' '
            || (ARRAY[
                'Александр', 'Дмитрий', 'Максим', 'Сергей', 'Андрей', 'Алексей', 'Артем', 'Илья',
                'Кирилл', 'Михаил', 'Никита', 'Матвей', 'Роман', 'Егор', 'Иван'
            ])[1 + (i * 11) % 15]
    END AS full_name,
    current_date
    - make_interval(
        years => CASE
            WHEN r_age < 0.12 THEN 7 + (r_age / 0.12 * 7)::INTEGER
            WHEN r_age < 0.27 THEN 14 + ((r_age - 0.12) / 0.15 * 4)::INTEGER
            WHEN r_age < 0.47 THEN 18 + ((r_age - 0.27) / 0.20 * 6)::INTEGER
            WHEN r_age < 0.87 THEN 25 + ((r_age - 0.47) / 0.40 * 25)::INTEGER
            ELSE 51 + ((r_age - 0.87) / 0.13 * 24)::INTEGER
        END,
        days => (r_year * 364)::INTEGER
    ) AS birth_date,
    '+79' || lpad((100000000 + i * 1733)::TEXT, 9, '0') AS phone,
    CASE WHEN r_mail < 0.7 THEN 'viewer' || i || '@mail.ru' END AS email,
    localtimestamp - make_interval(days => 50 + (r_reg * 400)::INTEGER) AS registered_at
FROM names
ORDER BY i;


-- Типы билетов
INSERT INTO ticket_types (code, name, price_coef) VALUES
    ('adult', 'взрослый', 1.00),
    ('child', 'детский', 0.60),
    ('discount', 'льготный', 0.80);


-- Приветственные баллы начисляются до первой оплаты.
INSERT INTO loyalty_transactions (viewer_id, operation, points, created_at)
SELECT viewer_id, 'correction', 50, registered_at FROM viewers ORDER BY viewer_id;

-- Билеты
-- Спрос считается в зрителях, а не в долях зала: сколько людей хотят попасть на сеанс
-- = 120 * популярность фильма * время * день недели * формат зала * новизна * случайный разброс.
-- Продано = min(спрос, вместимость), поэтому маленькие залы заполняются чаще больших.
-- Центральные места выбираются чаще крайних.
-- Исторические продажи с исходными ценами и датами загружаются одним блоком.
-- Проверки мест, возраста и баланса действуют и при загрузке.
CREATE TEMP TABLE tmp_tickets AS
WITH session_demand AS (
    SELECT
        s.session_id,
        s.hall_id,
        s.start_time,
        s.base_price,
        f.age_rating,
        h.seats_count,
        hp.rows_count,
        hp.seats_in_row,
        round(
            least(
                h.seats_count,
                120
                * fp.popularity
                * sl.demand
                * hp.attractiveness
                * CASE
                    WHEN extract(ISODOW FROM s.start_time) IN (6, 7) THEN 1.25
                    WHEN extract(ISODOW FROM s.start_time) = 5 AND s.start_time::TIME >= '17:00' THEN 1.2
                    ELSE 1.0
                END
                * greatest(0.6, least(1.2, 1.2 - 0.012 * (s.start_time::DATE - f.premiere_date)))
                * (0.8 + 0.4 * random())
            )
            -- будущие сеансы раскуплены частично: чем дальше сеанс, тем меньше продано
            * CASE
                WHEN s.start_time < localtimestamp THEN 1.0
                ELSE greatest(0.1, 0.7 - 0.1 * (s.start_time::DATE - current_date))
            END
        )::INTEGER AS sold
    FROM sessions AS s
    INNER JOIN films AS f ON s.film_id = f.film_id
    INNER JOIN tmp_film_params AS fp ON f.title = fp.title
    INNER JOIN halls AS h ON s.hall_id = h.hall_id
    INNER JOIN tmp_hall_params AS hp ON h.hall_number = hp.hall_number
    INNER JOIN tmp_slots AS sl ON s.start_time::TIME = sl.slot_time
    WHERE s.status <> 'cancelled'
      -- Резервируем последние два дня для демонстрации отмен и переносов.
      AND s.start_time::date < current_date + 6
),

seat_choice AS (
    SELECT
        sd.*,
        st.seat_id,
        row_number() OVER (
            PARTITION BY sd.session_id
            ORDER BY power(
                random(),
                1.0 / (
                    1.0
                    / (
                        1.0
                        + 0.35 * abs(st.row_number - (sd.rows_count + 1) / 2.0)
                        + 0.25 * abs(st.seat_number - (sd.seats_in_row + 1) / 2.0)
                    )
                )
            ) DESC
        ) AS rn
    FROM session_demand AS sd
    INNER JOIN seats AS st ON sd.hall_id = st.hall_id
),

-- Время всех залов разбито на одинаковые непересекающиеся слоты.
-- В каждом слоте выдаём зрителю не более одного билета на все залы вместе.
audience AS (
    SELECT viewer_id, birth_date, junior,
           row_number() OVER (PARTITION BY junior ORDER BY random()) - 1 AS pos,
           count(*) OVER (PARTITION BY junior) AS pool_size
    FROM (
        SELECT viewer_id, birth_date, birth_date > current_date - INTERVAL '19 years' AS junior
        FROM viewers
    ) AS v
),
assignments AS (
    SELECT sc.*,
           row_number() OVER (PARTITION BY start_time, junior ORDER BY rn, hall_id) - 1 AS pos
    FROM (
        SELECT sc.*, (age_rating <= 6 AND rn % 3 = 0) AS junior
        FROM seat_choice sc WHERE rn <= sold
    ) sc
),
ticket_base AS (
    SELECT
        sc.*,
        v.viewer_id,
        extract(YEAR FROM age(sc.start_time::DATE, v.birth_date))::INTEGER AS viewer_age,
        random() AS r_status,
        random() AS r_channel,
        random() AS r_type,
        random() AS r_time
    FROM assignments AS sc
    JOIN audience AS v ON v.junior = sc.junior AND sc.pos < v.pool_size
      AND v.pos = (sc.pos + floor(extract(epoch FROM sc.start_time) / 600)::BIGINT * 17) % v.pool_size
      AND extract(YEAR FROM age(sc.start_time::DATE, v.birth_date)) >= sc.age_rating
),

ticket_attr AS (
    SELECT
        tb.*,
        CASE
            WHEN tb.start_time <= localtimestamp THEN
                CASE
                    WHEN tb.r_status < 0.03 THEN 'cancelled'
                    WHEN tb.r_status < 0.08 THEN 'paid'
                    ELSE 'used'
                END
            WHEN tb.r_status < 0.25 THEN 'booked'
            ELSE 'paid'
        END::ticket_status_enum AS status,
        CASE
            WHEN tb.r_channel < 0.75 THEN 'online'
            ELSE 'box_office'
        END::sales_channel_enum AS channel,
        CASE
            WHEN tb.viewer_age < 14 AND tb.age_rating <= 12 THEN 'child'
            WHEN (tb.viewer_age <= 21 OR tb.viewer_age >= 60) AND tb.r_type < 0.6 THEN 'discount'
            ELSE 'adult'
        END AS type_code
    FROM ticket_base AS tb
),

ticket_time AS (
    SELECT
        ta.*,
        CASE
            -- касса: незадолго до сеанса
            WHEN ta.channel = 'box_office' AND ta.start_time <= localtimestamp
                THEN ta.start_time - make_interval(mins => 10 + (ta.r_time * 180)::INTEGER)
            WHEN ta.start_time <= localtimestamp
                THEN ta.start_time - make_interval(mins => 60 + (ta.r_time * 10 * 24 * 60)::INTEGER)
            -- будущие сеансы: билет куплен за последние 6 дней
            ELSE localtimestamp - make_interval(mins => 5 + (ta.r_time * 6 * 24 * 60)::INTEGER)
        END AS created_at
    FROM ticket_attr AS ta
),
-- Один билет на зрителя оплачиваем из приветственных 50 баллов.
-- Списание и начисление выполняют те же триггеры, что и при обычной продаже.
priced AS (
    SELECT tt.*, tp.ticket_type_id, round(tt.base_price * tp.price_coef, 2) AS price
    FROM ticket_time AS tt JOIN ticket_types AS tp ON tt.type_code = tp.code
),
payment AS (
    SELECT p.*, (status IN ('paid', 'used') AND channel = 'online' AND price BETWEEN 1 AND 500) AS eligible
    FROM priced AS p
)

SELECT
    tt.session_id,
    tt.seat_id,
    tt.viewer_id,
    tt.ticket_type_id,
    tt.status,
    tt.channel AS sales_channel,
    CASE
        WHEN tt.status = 'booked' THEN NULL
        WHEN eligible AND row_number() OVER (
            PARTITION BY viewer_id, eligible ORDER BY created_at, session_id
        ) = 1 THEN 'points'
        WHEN tt.channel = 'online' THEN 'online'
        WHEN tt.r_channel > 0.8 THEN 'cash'
        ELSE 'card'
    END::payment_method_enum AS payment_method,
    tt.price,
    tt.created_at,
    CASE WHEN tt.status <> 'booked' THEN tt.created_at + INTERVAL '2 minutes' END AS paid_at
FROM payment AS tt;

DO $load$
BEGIN
    ALTER TABLE tickets DISABLE TRIGGER tickets_live;
    INSERT INTO tickets (
        session_id, seat_id, viewer_id, ticket_type_id, status, sales_channel,
        payment_method, price, created_at, paid_at
    )
    SELECT session_id, seat_id, viewer_id, ticket_type_id, status, sales_channel,
           payment_method, price, created_at, paid_at
    FROM tmp_tickets ORDER BY session_id, seat_id;
    ALTER TABLE tickets ENABLE TRIGGER tickets_live;
END;
$load$;

-- Демонстрационные ситуации для update_schedule.
-- На последние два дня билеты не продаются (см. генерацию билетов), поэтому эти сеансы
-- можно отменить или перенести. Фильмы выбираются по фактическим продажам за 7 дней,
-- по тем же правилам, что использует процедура (взвешенная заполняемость, от 3 сеансов,
-- фильм еще в прокате): самый популярный и самый непопулярный.
-- 1) Перенос в больший зал: через 6 дней в 19:30 освобождаем зал 3 (100 мест),
--    а в зале 6 (60 мест) в это время ставим самый популярный фильм.
-- 2) Отмена: через 7 дней два показа самого непопулярного фильма в зале 3 (19:30 и 22:40),
--    лишний процедура отменит. Для оставшегося освобождаем малый зал 7 (перенос в меньший зал).
DO $demo$
DECLARE
    v_popular   INTEGER;
    v_unpopular INTEGER;
BEGIN
    CREATE TEMP TABLE tmp_demo_stats ON COMMIT DROP AS
    SELECT x.film_id, sum(x.sold)::NUMERIC / sum(x.seats_count) AS load
    FROM (
        SELECT s.session_id, s.film_id, h.seats_count, count(t.ticket_id) AS sold
        FROM sessions AS s
        INNER JOIN halls AS h ON s.hall_id = h.hall_id
        LEFT JOIN tickets AS t ON s.session_id = t.session_id AND t.status IN ('paid', 'used')
        WHERE
            s.status <> 'cancelled'
            AND s.start_time >= localtimestamp - INTERVAL '7 days'
            AND s.start_time < localtimestamp
        GROUP BY s.session_id, s.film_id, h.seats_count
    ) AS x
    WHERE EXISTS (
        SELECT FROM sessions AS s2
        WHERE s2.film_id = x.film_id AND s2.status = 'scheduled' AND s2.start_time >= localtimestamp
    )
    GROUP BY x.film_id
    HAVING count(*) >= 3;

    SELECT film_id INTO v_popular FROM tmp_demo_stats ORDER BY load DESC, film_id LIMIT 1;
    SELECT film_id INTO v_unpopular FROM tmp_demo_stats
    WHERE film_id <> v_popular ORDER BY load, film_id LIMIT 1;

    UPDATE sessions SET film_id = v_popular
    WHERE hall_id = (SELECT hall_id FROM halls WHERE hall_number = 6)
      AND start_time = current_date + 6 + TIME '19:30';
    DELETE FROM sessions
    WHERE hall_id = (SELECT hall_id FROM halls WHERE hall_number = 3)
      AND start_time = current_date + 6 + TIME '19:30';

    UPDATE sessions SET film_id = v_unpopular
    WHERE hall_id = (SELECT hall_id FROM halls WHERE hall_number = 3)
      AND start_time IN (current_date + 7 + TIME '19:30', current_date + 7 + TIME '22:40');
    DELETE FROM sessions
    WHERE hall_id = (SELECT hall_id FROM halls WHERE hall_number = 7)
      AND start_time = current_date + 7 + TIME '19:30';

    DROP TABLE tmp_demo_stats;
END;
$demo$;


-- Отзывы
-- Пишут зрители, которые были на фильме (использованный билет); примерно каждый восьмой.
-- Оценка = качество фильма + случайный разброс.
INSERT INTO reviews (viewer_id, film_id, ticket_id, rating, comment, created_at)
WITH watched AS (
    SELECT DISTINCT ON (t.viewer_id, s.film_id)
        t.viewer_id,
        s.film_id,
        t.ticket_id,
        s.start_time,
        fp.quality
    FROM tickets AS t
    INNER JOIN sessions AS s ON t.session_id = s.session_id
    INNER JOIN films AS f ON s.film_id = f.film_id
    INNER JOIN tmp_film_params AS fp ON f.title = fp.title
    WHERE
        t.status = 'used'
        AND s.status = 'finished'
        AND t.viewer_id IS NOT NULL
    ORDER BY t.viewer_id, s.film_id, s.start_time
),

rated AS (
    SELECT
        w.*,
        greatest(1, least(10, round(w.quality + (random() + random() + random() - 1.5) * 2.5)))::SMALLINT AS rating,
        random() AS r_comment,
        random() AS r_time
    FROM watched AS w
    WHERE random() < 0.125
)

SELECT
    viewer_id,
    film_id,
    ticket_id,
    rating,
    CASE
        WHEN r_comment < 0.3 THEN NULL
        WHEN rating >= 9 THEN
            (ARRAY[
                'Шедевр, обязательно пересмотрю', 'Лучший фильм за последнее время',
                'Отличная игра актеров и сюжет', 'Смотрели всей семьей, всем понравилось'
            ])[1 + (r_comment * 100)::INTEGER % 4]
        WHEN rating >= 7 THEN
            (ARRAY[
                'Хороший фильм, рекомендую', 'Интересно, но концовка слабее начала',
                'Красивая картинка и музыка', 'Время прошло незаметно'
            ])[1 + (r_comment * 100)::INTEGER % 4]
        WHEN rating >= 5 THEN
            (ARRAY[
                'Неплохо, но на один раз', 'Ожидал большего', 'Средне, есть затянутые моменты',
                'Можно посмотреть, если нечего делать'
            ])[1 + (r_comment * 100)::INTEGER % 4]
        ELSE
            (ARRAY[
                'Скучно, ушел с середины', 'Сюжет не продуман', 'Зря потраченное время',
                'Слабая игра актеров'
            ])[1 + (r_comment * 100)::INTEGER % 4]
    END AS comment,
    least(localtimestamp, start_time + make_interval(hours => 3 + (r_time * 72)::INTEGER)) AS created_at
FROM rated
ORDER BY created_at;


-- Попкорн-бар
INSERT INTO product_categories (name) VALUES
    ('Попкорн'), ('Напитки'), ('Снеки'), ('Сладости'), ('Горячее'), ('Комбо');

-- weight - насколько часто товар покупают (только для генерации)
CREATE TEMP TABLE tmp_products (
    name     VARCHAR(100),
    category VARCHAR(50),
    price    NUMERIC,
    weight   NUMERIC,
    active   BOOLEAN
);

INSERT INTO tmp_products VALUES
    ('Попкорн соленый S', 'Попкорн', 250, 1.0, TRUE),
    ('Попкорн соленый M', 'Попкорн', 350, 1.5, TRUE),
    ('Попкорн соленый L', 'Попкорн', 450, 1.2, TRUE),
    ('Попкорн карамельный S', 'Попкорн', 290, 1.0, TRUE),
    ('Попкорн карамельный M', 'Попкорн', 390, 1.4, TRUE),
    ('Попкорн карамельный L', 'Попкорн', 490, 1.1, TRUE),
    ('Попкорн сырный M', 'Попкорн', 390, 0.7, TRUE),
    ('Кока-кола 0.5', 'Напитки', 190, 1.5, TRUE),
    ('Кока-кола 1.0', 'Напитки', 290, 1.0, TRUE),
    ('Спрайт 0.5', 'Напитки', 190, 0.8, TRUE),
    ('Вода без газа 0.5', 'Напитки', 120, 0.9, TRUE),
    ('Сок апельсиновый 0.3', 'Напитки', 170, 0.6, TRUE),
    ('Чай черный', 'Напитки', 150, 0.4, TRUE),
    ('Кофе латте', 'Напитки', 220, 0.6, TRUE),
    ('Молочный коктейль', 'Напитки', 260, 0.5, TRUE),
    ('Начос с сырным соусом', 'Снеки', 320, 0.8, TRUE),
    ('Чипсы картофельные', 'Снеки', 180, 0.6, TRUE),
    ('Арахис соленый', 'Снеки', 150, 0.3, TRUE),
    ('Сухарики', 'Снеки', 120, 0.3, FALSE),
    ('Шоколадный батончик', 'Сладости', 110, 0.6, TRUE),
    ('Мармелад', 'Сладости', 160, 0.5, TRUE),
    ('Сахарная вата', 'Сладости', 200, 0.4, TRUE),
    ('Мороженое пломбир', 'Сладости', 180, 0.5, TRUE),
    ('Хот-дог классический', 'Горячее', 280, 0.6, TRUE),
    ('Хот-дог с сыром', 'Горячее', 320, 0.4, TRUE),
    ('Наггетсы 6 шт.', 'Горячее', 290, 0.4, TRUE),
    ('Картофель фри', 'Горячее', 220, 0.3, FALSE),
    ('Комбо "Для двоих"', 'Комбо', 790, 0.7, TRUE),
    ('Комбо "Классика"', 'Комбо', 520, 0.9, TRUE),
    ('Комбо "Детский"', 'Комбо', 420, 0.5, TRUE);

INSERT INTO products (name, category_id, price, is_active)
SELECT
    tp.name,
    pc.category_id,
    tp.price,
    tp.active
FROM tmp_products AS tp
INNER JOIN product_categories AS pc ON tp.category = pc.name;

-- Чеки: примерно каждый девятый зритель прошедшего сеанса заходит в бар за 0-25 минут до начала
INSERT INTO bar_orders (viewer_id, session_id, order_time, payment_method)
SELECT
    t.viewer_id,
    t.session_id,
    s.start_time - make_interval(mins => (random() * 25)::INTEGER) AS order_time,
    CASE WHEN random() < 0.75 THEN 'card' ELSE 'cash' END::payment_method_enum AS payment_method
FROM tickets AS t
INNER JOIN sessions AS s ON t.session_id = s.session_id
WHERE
    t.status = 'used'
    AND random() < 0.11
ORDER BY order_time;

-- Позиции чека: от 1 до 3 разных товаров, популярные товары выбираются чаще
INSERT INTO bar_order_items (order_id, product_id, quantity, unit_price)
WITH order_size AS (
    SELECT
        order_id,
        1 + floor(random() * 3)::INTEGER AS items_count
    FROM bar_orders
),

choice AS (
    SELECT
        os.order_id,
        os.items_count,
        p.product_id,
        p.price,
        row_number() OVER (
            PARTITION BY os.order_id
            ORDER BY power(random(), 1.0 / tp.weight) DESC
        ) AS rn
    FROM order_size AS os
    CROSS JOIN products AS p
    INNER JOIN tmp_products AS tp ON p.name = tp.name
    WHERE p.is_active
)

SELECT
    order_id,
    product_id,
    CASE WHEN random() < 0.15 THEN 2 ELSE 1 END AS quantity,
    price
FROM choice
WHERE rn <= items_count
ORDER BY order_id, product_id;


-- Убираем временные таблицы
DROP TABLE tmp_tickets, tmp_hall_params, tmp_film_params, tmp_slots, tmp_products;


-- Итог: количество строк в таблицах
SELECT
    t.table_name,
    t.rows_count
FROM (
    VALUES
        (1, 'halls', (SELECT count(*) FROM halls)),
        (2, 'seats', (SELECT count(*) FROM seats)),
        (3, 'genres', (SELECT count(*) FROM genres)),
        (4, 'films', (SELECT count(*) FROM films)),
        (5, 'sessions', (SELECT count(*) FROM sessions)),
        (6, 'viewers', (SELECT count(*) FROM viewers)),
        (7, 'ticket_types', (SELECT count(*) FROM ticket_types)),
        (8, 'tickets', (SELECT count(*) FROM tickets)),
        (9, 'loyalty_transactions', (SELECT count(*) FROM loyalty_transactions)),
        (10, 'reviews', (SELECT count(*) FROM reviews)),
        (11, 'product_categories', (SELECT count(*) FROM product_categories)),
        (12, 'products', (SELECT count(*) FROM products)),
        (13, 'bar_orders', (SELECT count(*) FROM bar_orders)),
        (14, 'bar_order_items', (SELECT count(*) FROM bar_order_items)),
        (15, 'schedule_log', (SELECT count(*) FROM schedule_log))
) AS t (n, table_name, rows_count)
ORDER BY t.n;
