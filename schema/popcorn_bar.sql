SET search_path TO cinemamax;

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
