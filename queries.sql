SET search_path TO cinemamax;

-- 1.	Найти залы, где заполняемость сеансов превышает 90% в среднем за неделю. Вывести номер зала и среднюю заполняемость.
WITH session_load AS (
    SELECT
        s.session_id,
        s.hall_id,
        count(t.ticket_id)::NUMERIC / h.seats_count AS load
    FROM sessions AS s
    INNER JOIN halls AS h ON s.hall_id = h.hall_id
    LEFT JOIN tickets AS t
        ON
            s.session_id = t.session_id
            AND t.status IN ('paid', 'used')
    WHERE
        s.status <> 'cancelled'
        AND s.start_time >= localtimestamp - INTERVAL '7 days'
        AND s.start_time < localtimestamp
    GROUP BY s.session_id, s.hall_id, h.seats_count
)

SELECT
    h.hall_number,
    count(*) AS sessions_count,
    round(avg(sl.load) * 100, 1) AS avg_load_percent
FROM session_load AS sl
INNER JOIN halls AS h ON sl.hall_id = h.hall_id
GROUP BY h.hall_number
HAVING avg(sl.load) > 0.9
ORDER BY avg_load_percent DESC;


-- 2.	Найти фильмы, которые показываются более 30 дней, но имеют средний рейтинг ниже 5. Вывести название фильма и средний рейтинг.
WITH film_period AS (
    SELECT
        film_id,
        max(start_time)::DATE - min(start_time)::DATE AS days_on_screen
    FROM sessions
    WHERE status <> 'cancelled'
      AND start_time <= localtimestamp
    GROUP BY film_id
    HAVING max(start_time)::DATE - min(start_time)::DATE > 30
)

SELECT
    f.title,
    fp.days_on_screen,
    count(r.review_id) AS reviews_count,
    round(avg(r.rating), 2) AS avg_rating
FROM films AS f
INNER JOIN film_period AS fp ON f.film_id = fp.film_id
INNER JOIN reviews AS r ON f.film_id = r.film_id
GROUP BY f.film_id, f.title, fp.days_on_screen
HAVING avg(r.rating) < 5
ORDER BY avg_rating;


-- 3.	Найти дни недели, когда кинотеатр посещают чаще всего. Вывести день недели и среднее количество зрителей.
--    Берутся только полностью прошедшие дни: сегодняшний еще не закончился и занизил бы среднее.
WITH daily_viewers AS (
    SELECT
        s.start_time::DATE AS show_date,
        count(t.ticket_id) AS viewers
    FROM sessions AS s
    LEFT JOIN tickets AS t
        ON
            s.session_id = t.session_id
            AND t.status = 'used'
    WHERE
        s.status <> 'cancelled'
        AND s.start_time < current_date
    GROUP BY s.start_time::DATE
)

SELECT
    (ARRAY[
        'Понедельник', 'Вторник', 'Среда', 'Четверг', 'Пятница', 'Суббота', 'Воскресенье'
    ])[extract(ISODOW FROM show_date)::INTEGER] AS day_of_week,
    count(*) AS days_count,
    round(avg(viewers), 1) AS avg_viewers
FROM daily_viewers
GROUP BY extract(ISODOW FROM show_date)
ORDER BY avg_viewers DESC;


-- 4.	Найти места, которые бронируются чаще всего (топ-10). Вывести ряд, номер места и количество бронирований.
SELECT
    h.hall_number,
    st.row_number,
    st.seat_number,
    count(t.ticket_id) AS bookings_count
FROM seats AS st
INNER JOIN halls AS h ON st.hall_id = h.hall_id
INNER JOIN tickets AS t
    ON
        st.seat_id = t.seat_id
        AND t.status <> 'cancelled'
GROUP BY st.seat_id, h.hall_number, st.row_number, st.seat_number
ORDER BY bookings_count DESC, h.hall_number ASC, st.row_number ASC, st.seat_number ASC
LIMIT 10;
