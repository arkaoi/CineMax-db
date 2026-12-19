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
--      (все залы кинотеатра).
--    - Спрос фильма в слот (время суток) = среднее число проданных билетов на сеанс фильма
--      в это время суток за последние 14 дней.
--      Чтобы новый фильм с 1-2 сеансами не получил случайно завышенную или заниженную оценку,
--      используется сглаживание: к реальным сеансам добавляются k = 3 "виртуальных" сеанса
--      со средним значением (байесовское среднее):
--        спрос фильма       = (сумма продаж фильма + k * среднее по кинотеатру) / (сеансов + k)
--        спрос в слот       = (сумма продаж в слоте + k * спрос фильма * коэф. слота) / (сеансов в слоте + k)
--      Коэффициент слота - насколько это время суток в среднем популярнее остальных.
--    - Распроданный сеанс (продано 95% мест и больше) показывает не спрос, а только его
--      нижнюю границу: часть желающих не попала в зал. Для таких сеансов спрос принимается
--      на 25% выше проданного (demand_est). Это допущение модели, его можно менять.
--    - Ожидаемые зрители = min(спрос, вместимость зала);
--      ожидаемая выручка = зрители * средняя цена билета в этом зале в это время суток.
--    - Распределение: для каждого времени суток ищется точный максимум суммарной выручки.
--      Цена у залов разная, поэтому простое "большой спрос - в большой зал" не годится.
--      Динамическое программирование: фильмы добавляются по одному, для каждого набора
--      занятых залов хранится лучший вариант. Фильм может не получить зал, занять один
--      или два (во второй идет остаток спроса, который не поместился в первый).
--    - current_avg_revenue - сколько в среднем приносил сеанс в этом зале в это время суток,
--      для сравнения с ожидаемой выручкой.
--    Пример: SELECT * FROM v_optimal_schedule;
--            SELECT sum(expected_revenue), sum(current_avg_revenue) FROM v_optimal_schedule;
DROP VIEW IF EXISTS v_optimal_schedule;
CREATE VIEW v_optimal_schedule AS
WITH RECURSIVE slot_sessions AS (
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
        coalesce(sum(t.price), 0) AS revenue,
        CASE
            WHEN count(t.ticket_id) >= 0.95 * h.seats_count THEN count(t.ticket_id) * 1.25
            ELSE count(t.ticket_id)
        END AS demand_est
    FROM sessions AS s
    INNER JOIN halls AS h ON s.hall_id = h.hall_id
    LEFT JOIN tickets AS t
        ON
            s.session_id = t.session_id
            AND t.status IN ('paid', 'used')
    WHERE
        s.status <> 'cancelled'
        AND s.start_time >= localtimestamp - INTERVAL '14 days'
        AND s.start_time < localtimestamp
    GROUP BY s.session_id, s.film_id, s.hall_id, s.start_time, h.seats_count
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
    WHERE EXISTS (SELECT 1 FROM seats AS st
WHERE st.hall_id = h.hall_id)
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
        avg(ss.demand_est) / nullif((SELECT avg(ss2.demand_est) FROM slot_sessions AS ss2), 0) AS factor
    FROM slot_sessions AS ss
    GROUP BY ss.period_no
),

film_avg AS (
    SELECT
        fos.film_id,
        (coalesce(sum(ss.demand_est), 0) + 3 * (SELECT avg(ss2.demand_est) FROM slot_sessions AS ss2))
        / (count(ss.session_id) + 3) AS avg_sold
    FROM films_on_screen AS fos
    LEFT JOIN slot_sessions AS ss ON fos.film_id = ss.film_id
    GROUP BY fos.film_id
),

film_period AS (
    SELECT
        ss.film_id,
        ss.period_no,
        sum(ss.demand_est) AS sum_sold,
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

-- Для каждого зала и времени суток считаем фактическую цену билета.
-- Нет продаж — нет основания прогнозировать выручку этой пары.
hall_prices AS (
    SELECT
ss.hall_id,
ss.period_no,
           sum(ss.revenue) / nullif(sum(ss.sold), 0) AS price,
           avg(ss.revenue) AS avg_revenue
    FROM slot_sessions AS ss
    GROUP BY ss.hall_id, ss.period_no
    HAVING sum(ss.sold) > 0
),

halls_by_period AS (
    SELECT
h.*,
hp.period_no,
hp.price,
hp.avg_revenue,
           row_number() OVER (PARTITION BY hp.period_no ORDER BY h.hall_id)::INT - 1 AS pos,
           repeat('0', count(*) OVER (PARTITION BY hp.period_no)::INT)::VARBIT AS empty_mask
    FROM hall_prices AS hp INNER JOIN regular_halls AS h ON hp.hall_id = h.hall_id
),

-- Варианты для каждого фильма — пропустить, занять один зал или два.
-- Сначала заполняем более дорогой зал, во второй идёт только остаток спроса.
options AS (
    SELECT
d.period_no,
d.film_id,
a.hall_id AS first_id,
b.hall_id AS second_id,
           least(d.demand, a.seats_count) AS first_sold,
           least(d.demand - a.seats_count, b.seats_count) AS second_sold,
           set_bit(set_bit(a.empty_mask, a.pos, 1), b.pos, 1) AS mask,
           a.price AS first_price,
b.price AS second_price
    FROM demand AS d
    INNER JOIN halls_by_period AS a ON d.period_no = a.period_no
    INNER JOIN halls_by_period AS b ON a.period_no = b.period_no
        AND (a.price, a.hall_id) > (b.price, b.hall_id) AND d.demand > a.seats_count
    WHERE d.demand > 0
    UNION ALL
    SELECT
d.period_no,
d.film_id,
a.hall_id,
NULL,
least(d.demand, a.seats_count),
           NULL,
set_bit(a.empty_mask, a.pos, 1),
a.price,
NULL
    FROM demand AS d INNER JOIN halls_by_period AS a ON d.period_no = a.period_no
    WHERE d.demand > 0
    UNION ALL
    SELECT
d.period_no,
d.film_id,
NULL,
NULL,
0,
NULL,
a.empty_mask,
0,
NULL
    FROM demand AS d INNER JOIN halls_by_period AS a ON d.period_no = a.period_no
    WHERE d.demand > 0 AND a.pos = 0
),

choices AS MATERIALIZED (
    SELECT
o.*,
           dense_rank() OVER (PARTITION BY o.period_no ORDER BY o.film_id) AS step,
           row_number() OVER (ORDER BY o.period_no, o.film_id, o.first_id, o.second_id) AS choice_id,
           o.first_sold * o.first_price + coalesce(o.second_sold * o.second_price, 0) AS revenue
    FROM options AS o
),

-- Динамическое программирование. После каждого фильма достаточно хранить
-- лучший вариант для каждого набора занятых залов (128 наборов при 7 залах).
plans (period_no, step, occupied, total, selected) AS (
    SELECT
period_no,
0::BIGINT,
empty_mask,
0::NUMERIC,
ARRAY[]::BIGINT[]
    FROM halls_by_period
WHERE pos = 0
    UNION ALL
    (
        SELECT DISTINCT ON (p.period_no, p.occupied | c.mask)
               p.period_no,
c.step,
p.occupied | c.mask,
               p.total + c.revenue,
array_append(p.selected, c.choice_id)
        FROM plans AS p
        INNER JOIN choices AS c ON p.period_no = c.period_no AND c.step = p.step + 1
        WHERE (c.mask & ~p.occupied) = c.mask
        ORDER BY p.period_no ASC, p.occupied | c.mask, p.total + c.revenue DESC, c.choice_id, p.selected ASC
    )
),

best AS (
    SELECT DISTINCT ON (period_no)
period_no,
selected
    FROM plans
ORDER BY period_no ASC, step DESC, total DESC, selected ASC
)

SELECT
    p.time_of_day,
    h.hall_number,
    h.screen_type,
    h.seats_count,
    f.title,
    round(x.sold) AS expected_viewers,
    round(100.0 * x.sold / h.seats_count, 1) AS expected_load_percent,
    round(x.sold * h.price) AS expected_revenue,
    round(h.avg_revenue) AS current_avg_revenue
FROM best AS b
INNER JOIN choices AS c ON b.period_no = c.period_no AND c.choice_id = any(b.selected)
CROSS JOIN LATERAL (VALUES (c.first_id, c.first_sold), (c.second_id, c.second_sold)) AS x (hall_id, sold)
INNER JOIN halls_by_period AS h ON c.period_no = h.period_no AND x.hall_id = h.hall_id
INNER JOIN periods AS p ON c.period_no = p.period_no
INNER JOIN films AS f ON c.film_id = f.film_id
ORDER BY p.period_no ASC, h.seats_count DESC, h.hall_number ASC;
