DROP SCHEMA IF EXISTS cinemamax CASCADE;
CREATE SCHEMA cinemamax;
SET search_path TO cinemamax;

-- Тип экрана
CREATE TYPE screen_type_enum AS ENUM ('standard', 'IMAX', '4DX');

-- Залы и места
CREATE TABLE halls (
    hall_id      SERIAL           PRIMARY KEY,
    hall_number  INTEGER          NOT NULL UNIQUE               CHECK (hall_number > 0),
    seats_count  INTEGER          NOT NULL CHECK (seats_count > 0),
    screen_type  screen_type_enum NOT NULL DEFAULT 'standard',
    sound_system VARCHAR(50)      NOT NULL,
    opens_at     TIME             NOT NULL DEFAULT TIME '06:00' CHECK (opens_at >= TIME '06:00')
);
COMMENT ON TABLE halls IS 'Кинозалы';
COMMENT ON COLUMN halls.seats_count IS 'Вместимость зала (должна совпадать с числом строк в seats)';
COMMENT ON COLUMN halls.opens_at IS 'Время открытия зала в рабочем дне кинотеатра (06:00 - 06:00 следующих суток)';

CREATE FUNCTION hall_is_open(p_hall_id INTEGER, p_start TIMESTAMP)
RETURNS BOOLEAN AS $$
    SELECT p_start::TIME - INTERVAL '6 hours' >= opens_at - INTERVAL '6 hours'
    FROM halls
    WHERE hall_id = p_hall_id;
$$ LANGUAGE sql STABLE SET search_path = cinemamax, pg_temp;

-- Схема мест в зале
CREATE TABLE seats (
    seat_id     SERIAL   PRIMARY KEY,
    hall_id     INTEGER  NOT NULL REFERENCES halls (hall_id) ON DELETE CASCADE,
    row_number  SMALLINT NOT NULL CHECK (row_number > 0),
    seat_number SMALLINT NOT NULL CHECK (seat_number > 0),
    CONSTRAINT uq_seat_in_hall UNIQUE (hall_id, row_number, seat_number)
);
COMMENT ON TABLE seats IS 'Места в залах (ряд, номер)';


-- Фильмы
CREATE TABLE genres (
    genre_id SERIAL      PRIMARY KEY,
    name     VARCHAR(50) NOT NULL UNIQUE
);
COMMENT ON TABLE genres IS 'Справочник жанров';


CREATE TABLE films (
    film_id       SERIAL       PRIMARY KEY,
    title         VARCHAR(200) NOT NULL,
    genre_id      INTEGER      NOT NULL REFERENCES genres (genre_id),
    duration_min  SMALLINT     NOT NULL CHECK (duration_min BETWEEN 1 AND 400),
    age_rating    SMALLINT     NOT NULL CHECK (age_rating IN (0, 6, 12, 16, 18)),
    premiere_date DATE         NOT NULL,
    CONSTRAINT uq_film UNIQUE (title, premiere_date)
);
COMMENT ON TABLE films IS 'Фильмы';
COMMENT ON COLUMN films.age_rating IS 'Возрастной рейтинг: 0+, 6+, 12+, 16+, 18+ (минимальный возраст зрителя)';


-- Сеансы
CREATE TABLE sessions (
    session_id SERIAL        PRIMARY KEY,
    film_id    INTEGER       NOT NULL REFERENCES films (film_id),
    hall_id    INTEGER       NOT NULL REFERENCES halls (hall_id),
    start_time TIMESTAMP     NOT NULL,
    base_price NUMERIC(8, 2) NOT NULL CHECK (base_price > 0)
);
COMMENT ON TABLE sessions IS 'Сеансы';
COMMENT ON COLUMN sessions.base_price IS 'Цена взрослого билета на сеанс; цены остальных типов считаются через ticket_types.price_coef';

CREATE INDEX idx_sessions_film ON sessions (film_id);
CREATE INDEX idx_sessions_hall ON sessions (hall_id, start_time);
CREATE INDEX idx_sessions_start ON sessions (start_time);
