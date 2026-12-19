SET search_path TO cinemamax;

-- Программа лояльности
CREATE TYPE loyalty_operation_enum AS ENUM ('accrual', 'redemption', 'correction');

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

-- Одна операция каждого типа на билет. Коррекция по билету возвращает списанные баллы.
CREATE UNIQUE INDEX uq_loyalty_ticket_operation ON loyalty_transactions (ticket_id, operation);
ALTER TABLE loyalty_transactions ADD CHECK (ticket_id IS NOT NULL OR operation = 'correction');
ALTER TABLE tickets ADD CHECK (
    CASE WHEN payment_method = 'points'
         THEN points_spent > 0 AND points_spent = ceil(price / 10) AND status <> 'booked'
         ELSE points_spent = 0 END
);
ALTER TABLE reviews ALTER COLUMN ticket_id SET NOT NULL;
CREATE INDEX idx_reviews_ticket ON reviews (ticket_id);
