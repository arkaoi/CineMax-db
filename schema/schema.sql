DROP SCHEMA IF EXISTS cinemamax CASCADE;
CREATE SCHEMA cinemamax;
SET search_path TO cinemamax;

-- Тип экрана
CREATE TYPE screen_type_enum AS ENUM ('standard', 'IMAX', '4DX');

-- Статус билета
CREATE TYPE ticket_status_enum AS ENUM ('booked', 'paid', 'used', 'cancelled');

-- Канал продажи
CREATE TYPE sales_channel_enum AS ENUM ('online', 'box_office');

-- Способ оплаты
CREATE TYPE payment_method_enum AS ENUM ('cash', 'card', 'online', 'points');

-- Программа лояльности
CREATE TYPE loyalty_operation_enum AS ENUM ('accrual', 'redemption', 'correction');

-- Залы и места
CREATE TABLE halls (
    hall_id      SERIAL           PRIMARY KEY,
    hall_number  INTEGER          NOT NULL UNIQUE CHECK (hall_number > 0),
    seats_count  INTEGER          NOT NULL CHECK (seats_count > 0),
    screen_type  screen_type_enum NOT NULL DEFAULT 'standard',
    sound_system VARCHAR(50)      NOT NULL
);
COMMENT ON TABLE halls IS 'Кинозалы';
COMMENT ON COLUMN halls.seats_count IS 'Вместимость зала (должна совпадать с числом строк в seats)';

-- Схема мест в зале
CREATE TABLE seats (
    seat_id     SERIAL   PRIMARY KEY,
    hall_id     INTEGER  NOT NULL REFERENCES halls (hall_id) ON DELETE CASCADE,
    row_number  SMALLINT NOT NULL CHECK (row_number > 0),
    seat_number SMALLINT NOT NULL CHECK (seat_number > 0),
    is_vip      BOOLEAN  NOT NULL DEFAULT FALSE,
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

-- Баланс баллов у зрителя
ALTER TABLE viewers
    ADD COLUMN loyalty_points INTEGER NOT NULL DEFAULT 0 CHECK (loyalty_points >= 0);
COMMENT ON TABLE viewers IS 'Зрители (участники программы лояльности)';
COMMENT ON COLUMN viewers.loyalty_points IS 'Текущий баланс баллов (1 балл = 10 руб.)';

-- Оплата билета баллами
ALTER TABLE tickets
    ADD COLUMN points_spent INTEGER NOT NULL DEFAULT 0 CHECK (points_spent >= 0);

ALTER TABLE tickets
    ADD CONSTRAINT chk_points_need_viewer CHECK (
        payment_method IS DISTINCT FROM 'points' OR viewer_id IS NOT NULL
    );


-- История начисления и списания баллов
CREATE TABLE loyalty_transactions (
    transaction_id SERIAL                 PRIMARY KEY,
    viewer_id      INTEGER                NOT NULL REFERENCES viewers (viewer_id),
    ticket_id      INTEGER                REFERENCES tickets (ticket_id),
    operation      loyalty_operation_enum NOT NULL,
    points         INTEGER                NOT NULL CHECK (points <> 0),
    created_at     TIMESTAMP              NOT NULL DEFAULT now(),
    CONSTRAINT chk_points_sign CHECK (
        (operation = 'accrual' AND points > 0)
        OR (operation = 'redemption' AND points < 0)
         OR operation = 'correction'
    )
);
COMMENT ON TABLE loyalty_transactions IS 'Операции по баллам лояльности';

CREATE INDEX idx_loyalty_viewer ON loyalty_transactions (viewer_id);


-- Отзывы
CREATE TABLE reviews (
    review_id  SERIAL    PRIMARY KEY,
    viewer_id  INTEGER   NOT NULL REFERENCES viewers (viewer_id),
    film_id    INTEGER   NOT NULL REFERENCES films (film_id),
    ticket_id  INTEGER   REFERENCES tickets (ticket_id),
    rating     SMALLINT  NOT NULL CHECK (rating BETWEEN 1 AND 10),
    comment    TEXT,
    created_at TIMESTAMP NOT NULL DEFAULT now(),
    CONSTRAINT uq_review_viewer_film UNIQUE (viewer_id, film_id)
);
COMMENT ON TABLE reviews IS 'Отзывы зрителей о фильмах (оценка 1-10)';

CREATE INDEX idx_reviews_film ON reviews (film_id);


-- Категории товаров
CREATE TABLE product_categories (
    category_id SERIAL      PRIMARY KEY,
    name        VARCHAR(50) NOT NULL UNIQUE
);

-- Товары
CREATE TABLE products (
    product_id  SERIAL        PRIMARY KEY,
    name        VARCHAR(100)  NOT NULL UNIQUE,
    category_id INTEGER       NOT NULL REFERENCES product_categories (category_id),
    price       NUMERIC(8, 2) NOT NULL CHECK (price > 0),
    is_active   BOOLEAN       NOT NULL DEFAULT TRUE
);
COMMENT ON TABLE products IS 'Товары попкорн-бара';

-- Чеки
CREATE TABLE bar_orders (
    order_id       SERIAL              PRIMARY KEY,
    viewer_id      INTEGER             REFERENCES viewers (viewer_id),
    session_id     INTEGER             REFERENCES sessions (session_id),
    order_time     TIMESTAMP           NOT NULL DEFAULT now(),
    payment_method payment_method_enum NOT NULL
);
COMMENT ON TABLE bar_orders IS 'Чеки попкорн-бара';

-- Позиции чека
CREATE TABLE bar_order_items (
    order_id   INTEGER       NOT NULL REFERENCES bar_orders (order_id) ON DELETE CASCADE,
    product_id INTEGER       NOT NULL REFERENCES products (product_id),
    quantity   SMALLINT      NOT NULL CHECK (quantity > 0),
    unit_price NUMERIC(8, 2) NOT NULL CHECK (unit_price >= 0),
    PRIMARY KEY (order_id, product_id)
);
COMMENT ON TABLE bar_order_items IS 'Позиции чека попкорн-бара';
