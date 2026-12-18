-- Управление расписанием: статус сеанса и журнал изменений

SET search_path TO cinemamax;

-- Статус сеанса
CREATE TYPE session_status_enum AS ENUM ('scheduled', 'cancelled', 'finished');

ALTER TABLE sessions
    ADD COLUMN status session_status_enum NOT NULL DEFAULT 'scheduled';


-- Журнал изменений в расписании
CREATE TABLE schedule_log (
    log_id      SERIAL      PRIMARY KEY,
    action      VARCHAR(20) NOT NULL CHECK (action IN ('add', 'cancel', 'move_hall')),
    session_id  INTEGER     REFERENCES sessions (session_id),
    film_id     INTEGER     REFERENCES films (film_id),
    old_hall_id INTEGER     REFERENCES halls (hall_id),
    new_hall_id INTEGER     REFERENCES halls (hall_id),
    reason      TEXT,
    created_at  TIMESTAMP   NOT NULL DEFAULT now()
);
COMMENT ON TABLE schedule_log IS 'Журнал автоматических изменений расписания';

-- Длительность синхронизируется с фильмом даже при изменении его карточки.
ALTER TABLE films ADD UNIQUE (film_id, duration_min);
ALTER TABLE sessions
    ADD COLUMN film_duration_min SMALLINT NOT NULL,
    ADD FOREIGN KEY (film_id, film_duration_min) REFERENCES films (film_id, duration_min) ON UPDATE CASCADE,
    ADD CONSTRAINT sessions_no_overlap EXCLUDE USING gist (
        int8range(hall_id, hall_id, '[]') WITH &&,
        tsrange(start_time, start_time + make_interval(mins => film_duration_min + 15), '[)') WITH &&
    ) WHERE (status <> 'cancelled');
