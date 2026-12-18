SET search_path TO cinemamax;

-- Статус билета
CREATE TYPE ticket_status_enum AS ENUM ('booked', 'paid', 'used', 'cancelled');

-- Канал продажи
CREATE TYPE sales_channel_enum AS ENUM ('online', 'box_office');

-- Способ оплаты
CREATE TYPE payment_method_enum AS ENUM ('cash', 'card', 'online', 'points');

-- Зрители
CREATE TABLE viewers (
    viewer_id     SERIAL       PRIMARY KEY,
    full_name     VARCHAR(150) NOT NULL,
    birth_date    DATE         NOT NULL CHECK (birth_date > DATE '1900-01-01'),
    phone         VARCHAR(20)  UNIQUE,
    email         VARCHAR(100) UNIQUE,
    registered_at TIMESTAMP    NOT NULL DEFAULT now()
);
COMMENT ON TABLE viewers IS 'Зрители';
COMMENT ON COLUMN viewers.birth_date IS 'Нужна для проверки возрастного рейтинга';


-- Справочник типов билетов
CREATE TABLE ticket_types (
    ticket_type_id SERIAL        PRIMARY KEY,
    code           VARCHAR(20)   NOT NULL UNIQUE,
    name           VARCHAR(50)   NOT NULL,
    price_coef     NUMERIC(3, 2) NOT NULL CHECK (price_coef > 0 AND price_coef <= 1)
);
COMMENT ON TABLE ticket_types IS 'Типы билетов: взрослый, детский, льготный';


-- Билеты
CREATE TABLE tickets (
    ticket_id      SERIAL             PRIMARY KEY,
    session_id     INTEGER            NOT NULL REFERENCES sessions (session_id),
    seat_id        INTEGER            NOT NULL REFERENCES seats (seat_id),
    viewer_id      INTEGER            REFERENCES viewers (viewer_id),
    ticket_type_id INTEGER            NOT NULL REFERENCES ticket_types (ticket_type_id),
    status         ticket_status_enum NOT NULL DEFAULT 'booked',
    sales_channel  sales_channel_enum NOT NULL,
    payment_method payment_method_enum,
    price          NUMERIC(8, 2)      NOT NULL CHECK (price >= 0),
    created_at     TIMESTAMP          NOT NULL DEFAULT now(),
    paid_at        TIMESTAMP,
    CONSTRAINT chk_paid_has_payment CHECK (
        status NOT IN ('paid', 'used') OR (payment_method IS NOT NULL AND paid_at IS NOT NULL)
    )
);
COMMENT ON TABLE tickets IS 'Билеты (онлайн и касса)';
COMMENT ON COLUMN tickets.price IS 'Фактическая цена продажи';

-- Одно место = один действующий билет
CREATE UNIQUE INDEX uq_ticket_seat_session
    ON tickets (session_id, seat_id)
    WHERE status <> 'cancelled';

CREATE INDEX idx_tickets_session ON tickets (session_id);
CREATE INDEX idx_tickets_viewer ON tickets (viewer_id);
CREATE INDEX idx_tickets_seat ON tickets (seat_id);
CREATE INDEX idx_tickets_created ON tickets (created_at);

-- Одновременно у зрителя может быть одна бронь на сеанс.
CREATE UNIQUE INDEX uq_active_booking ON tickets (session_id, viewer_id)
    WHERE status = 'booked' AND viewer_id IS NOT NULL;
