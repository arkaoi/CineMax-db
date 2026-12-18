-- Представления

SET search_path TO cinemamax;


-- 1. Динамика продаж: как меняется цена билета в зависимости от времени сеанса
--    (утро, день, вечер, ночь) и дня недели.
--    Время суток по началу сеанса: утро 06-12, день 12-17, вечер 17-22, ночь 22-06.
--    avg_base_price - средняя цена взрослого билета на сеанс (цена в расписании),
--    avg_ticket_price - средняя фактическая цена проданного билета (с учетом детских и льготных),
--    revenue - выручка от проданных билетов.
--    Пример: SELECT * FROM v_price_dynamics;
DROP VIEW IF EXISTS v_price_dynamics;
CREATE VIEW v_price_dynamics AS
WITH session_info AS (
    SELECT
        s.session_id,
        s.base_price,
        extract(ISODOW FROM s.start_time)::INTEGER AS dow,
        CASE
            WHEN s.start_time::TIME >= '06:00' AND s.start_time::TIME < '12:00' THEN 1
            WHEN s.start_time::TIME >= '12:00' AND s.start_time::TIME < '17:00' THEN 2
            WHEN s.start_time::TIME >= '17:00' AND s.start_time::TIME < '22:00' THEN 3
            ELSE 4
        END AS period_no
    FROM sessions AS s
    WHERE s.status <> 'cancelled'
),

ticket_stats AS (
    SELECT
        t.session_id,
        count(*) AS tickets_sold,
        sum(t.price) AS revenue
    FROM tickets AS t
    WHERE t.status IN ('paid', 'used')
    GROUP BY t.session_id
)

SELECT
    si.dow AS day_no,
    si.period_no,
    (ARRAY[
        'Понедельник', 'Вторник', 'Среда', 'Четверг', 'Пятница', 'Суббота', 'Воскресенье'
    ])[si.dow] AS day_of_week,
    (ARRAY['утро', 'день', 'вечер', 'ночь'])[si.period_no] AS time_of_day,
    count(*) AS sessions_count,
    round(avg(si.base_price), 2) AS avg_base_price,
    round(sum(ts.revenue) / nullif(sum(ts.tickets_sold), 0), 2) AS avg_ticket_price,
    coalesce(sum(ts.tickets_sold), 0) AS tickets_sold,
    coalesce(sum(ts.revenue), 0) AS revenue
FROM session_info AS si
LEFT JOIN ticket_stats AS ts ON si.session_id = ts.session_id
GROUP BY si.dow, si.period_no
ORDER BY si.dow, si.period_no;


-- 2. Популярность жанров: какие жанры наиболее популярны для каждого возрастного рейтинга.
--    Популярность = количество проданных билетов (оплачен / использован).
--    Для каждого рейтинга выводятся 3 самых популярных жанра и их доля в продажах рейтинга.
--    Пример: SELECT * FROM v_genre_popularity;
--            SELECT * FROM v_genre_popularity WHERE genre_rank = 1;
DROP VIEW IF EXISTS v_genre_popularity;
CREATE VIEW v_genre_popularity AS
WITH genre_sales AS (
    SELECT
        f.age_rating,
        g.name AS genre,
        count(DISTINCT f.film_id) AS films_count,
        count(t.ticket_id) AS tickets_sold
    FROM films AS f
    INNER JOIN genres AS g ON f.genre_id = g.genre_id
    INNER JOIN sessions AS s ON f.film_id = s.film_id
    INNER JOIN tickets AS t
        ON
            s.session_id = t.session_id
            AND t.status IN ('paid', 'used')
    GROUP BY f.age_rating, g.name
),

ranked AS (
    SELECT
        age_rating AS rating_no,
        genre,
        films_count,
        tickets_sold,
        age_rating || '+' AS age_rating,
        rank() OVER (PARTITION BY age_rating ORDER BY tickets_sold DESC) AS genre_rank,
        round(100.0 * tickets_sold / sum(tickets_sold) OVER (PARTITION BY age_rating), 1) AS share_percent
    FROM genre_sales
)

SELECT
    r.age_rating,
    r.genre_rank,
    r.genre,
    r.films_count,
    r.tickets_sold,
    r.share_percent
FROM ranked AS r
WHERE r.genre_rank <= 3
ORDER BY r.rating_no, r.genre_rank;


-- 3. (головоломка) Оптимальное расписание: какие фильмы показывать в какое время и в каких
--    залах, чтобы максимизировать выручку с учетом популярности фильмов и заполняемости залов.
--
--    Модель:
--    - Рассматриваются фильмы в прокате (есть сеансы в расписании) и обычные залы
--      (VIP-зал - отдельный формат, в расчет не берется).
--    - Спрос фильма в слот (время суток) = среднее число проданных билетов на сеанс фильма
--      в это время суток за последние 14 дней.
--      Чтобы новый фильм с 1-2 сеансами не получил случайно завышенную или заниженную оценку,
--      используется сглаживание: к реальным сеансам добавляются k = 3 "виртуальных" сеанса
--      со средним значением (байесовское среднее):
--        спрос фильма       = (сумма продаж фильма + k * среднее по кинотеатру) / (сеансов + k)
--        спрос в слот       = (сумма продаж в слоте + k * спрос фильма * коэф. слота) / (сеансов в слоте + k)
--      Коэффициент слота - насколько это время суток в среднем популярнее остальных.
--      Если сеансы были распроданы, реальный спрос мог быть выше - это ограничение модели.
--    - Ожидаемые зрители = min(спрос, вместимость зала);
--      ожидаемая выручка = зрители * средняя цена билета в этом зале в это время суток.
--    - Распределение: в каждом слоте фильмы сортируются по спросу, залы - по вместимости,
--      и самый востребованный фильм ставится в самый большой зал, второй - во второй и т.д.
--      Для функции min(спрос, вместимость) такое сопоставление отсортированных списков
--      дает максимум суммарного числа зрителей (так как для d1 >= d2 и c1 >= c2:
--      min(d1, c1) + min(d2, c2) >= min(d1, c2) + min(d2, c1)).
--    - Один фильм может стоять в нескольких залах в одном слоте, если его спрос больше
--      вместимости зала: оставшийся спрос переходит на следующий зал (как для блокбастеров).
--      Для простоты остаток считается один раз: фильм занимает максимум 2 зала в слоте.
--    - current_avg_revenue - сколько в среднем приносил сеанс в этом зале в это время суток,
--      для сравнения с ожидаемой выручкой.
--    Пример: SELECT * FROM v_optimal_schedule;
--            SELECT sum(expected_revenue), sum(current_avg_revenue) FROM v_optimal_schedule;
DROP VIEW IF EXISTS v_optimal_schedule;
CREATE VIEW v_optimal_schedule AS
WITH slot_sessions AS (
    SELECT
        s.session_id,
        s.film_id,
        s.hall_id,
        s.start_time,
        CASE
            WHEN s.start_time::TIME >= '06:00' AND s.start_time::TIME < '12:00' THEN 1
            WHEN s.start_time::TIME >= '12:00' AND s.start_time::TIME < '17:00' THEN 2
            WHEN s.start_time::TIME >= '17:00' AND s.start_time::TIME < '22:00' THEN 3
            ELSE 4
        END AS period_no,
        count(t.ticket_id) AS sold,
        coalesce(sum(t.price), 0) AS revenue
    FROM sessions AS s
    LEFT JOIN tickets AS t
        ON
            s.session_id = t.session_id
            AND t.status IN ('paid', 'used')
    WHERE
        s.status <> 'cancelled'
        AND s.start_time >= localtimestamp - INTERVAL '14 days'
        AND s.start_time < localtimestamp
    GROUP BY s.session_id, s.film_id, s.hall_id, s.start_time
),

films_on_screen AS (
    SELECT DISTINCT s.film_id
    FROM sessions AS s
    WHERE
        s.status = 'scheduled'
        AND s.start_time >= localtimestamp
),

regular_halls AS (
    SELECT
        h.hall_id,
        h.hall_number,
        h.seats_count,
        h.screen_type
    FROM halls AS h
    WHERE EXISTS (
        SELECT 1
        FROM seats AS st
        WHERE
            st.hall_id = h.hall_id
            AND NOT st.is_vip
    )
),

periods AS (
    SELECT
        p.period_no,
        p.time_of_day
    FROM (VALUES (1, 'утро'), (2, 'день'), (3, 'вечер'), (4, 'ночь')) AS p (period_no, time_of_day)
),

-- насколько каждое время суток популярнее среднего
period_factor AS (
    SELECT
        ss.period_no,
        avg(ss.sold) / (SELECT avg(ss2.sold) FROM slot_sessions AS ss2) AS factor
    FROM slot_sessions AS ss
    GROUP BY ss.period_no
),

film_avg AS (
    SELECT
        fos.film_id,
        (coalesce(sum(ss.sold), 0) + 3 * (SELECT avg(ss2.sold) FROM slot_sessions AS ss2))
        / (count(ss.session_id) + 3) AS avg_sold
    FROM films_on_screen AS fos
    LEFT JOIN slot_sessions AS ss ON fos.film_id = ss.film_id
    GROUP BY fos.film_id
),

film_period AS (
    SELECT
        ss.film_id,
        ss.period_no,
        sum(ss.sold) AS sum_sold,
        count(*) AS sessions_count
    FROM slot_sessions AS ss
    GROUP BY ss.film_id, ss.period_no
),

demand AS (
    SELECT
        fa.film_id,
        p.period_no,
        (coalesce(fp.sum_sold, 0) + 3 * fa.avg_sold * coalesce(pf.factor, 1))
        / (coalesce(fp.sessions_count, 0) + 3) AS demand
    FROM film_avg AS fa
    CROSS JOIN periods AS p
    LEFT JOIN film_period AS fp
        ON
            fa.film_id = fp.film_id
            AND p.period_no = fp.period_no
    LEFT JOIN period_factor AS pf ON p.period_no = pf.period_no
),

-- каждый фильм дает до двух "заявок" на зал в слоте: основной спрос и остаток
-- после самого большого зала
demand_units AS (
    SELECT
        d.film_id,
        d.period_no,
        d.demand AS unit_demand,
        1 AS unit_no
    FROM demand AS d
    UNION ALL
    SELECT
        d.film_id,
        d.period_no,
        d.demand - (SELECT max(rh.seats_count) FROM regular_halls AS rh) AS unit_demand,
        2 AS unit_no
    FROM demand AS d
    WHERE d.demand > (SELECT max(rh.seats_count) FROM regular_halls AS rh)
),

ranked_demand AS (
    SELECT
        du.*,
        row_number() OVER (PARTITION BY du.period_no ORDER BY du.unit_demand DESC, du.film_id ASC) AS rn
    FROM demand_units AS du
),

ranked_halls AS (
    SELECT
        rh.*,
        p.period_no,
        row_number() OVER (PARTITION BY p.period_no ORDER BY rh.seats_count DESC, rh.hall_id ASC) AS rn
    FROM regular_halls AS rh
    CROSS JOIN periods AS p
),

-- средняя цена проданного билета и средняя выручка сеанса в зале по времени суток
hall_period_stats AS (
    SELECT
        ss.hall_id,
        ss.period_no,
        sum(ss.revenue) / nullif(sum(ss.sold), 0) AS avg_ticket_price,
        avg(ss.revenue) AS avg_session_revenue
    FROM slot_sessions AS ss
    GROUP BY ss.hall_id, ss.period_no
)

SELECT
    p.time_of_day,
    rh.hall_number,
    rh.screen_type,
    rh.seats_count,
    f.title,
    round(least(rd.unit_demand, rh.seats_count)) AS expected_viewers,
    round(100.0 * least(rd.unit_demand, rh.seats_count) / rh.seats_count, 1) AS expected_load_percent,
    round(least(rd.unit_demand, rh.seats_count) * hps.avg_ticket_price) AS expected_revenue,
    round(hps.avg_session_revenue) AS current_avg_revenue
FROM ranked_halls AS rh
INNER JOIN periods AS p ON rh.period_no = p.period_no
INNER JOIN ranked_demand AS rd
    ON
        rh.period_no = rd.period_no
        AND rh.rn = rd.rn
INNER JOIN films AS f ON rd.film_id = f.film_id
LEFT JOIN hall_period_stats AS hps
    ON
        rh.hall_id = hps.hall_id
        AND rh.period_no = hps.period_no
ORDER BY rh.period_no ASC, rh.seats_count DESC, rh.hall_number ASC;
