SET search_path TO cinemamax;

CREATE FUNCTION prepare_session() RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = cinemamax, pg_temp AS $$
BEGIN
    IF NEW.status <> 'cancelled' AND EXISTS (
        SELECT FROM halls WHERE hall_id = NEW.hall_id AND opens_at > NEW.start_time::time
    ) THEN
        RAISE EXCEPTION 'Сеанс не может начаться до открытия зала';
    END IF;
    SELECT duration_min INTO STRICT NEW.film_duration_min FROM films WHERE film_id = NEW.film_id;
    IF TG_OP = 'UPDATE' AND (
        (OLD.hall_id, OLD.film_id, OLD.start_time) IS DISTINCT FROM
        (NEW.hall_id, NEW.film_id, NEW.start_time)
        OR NEW.status = 'cancelled'
    ) AND EXISTS (
        SELECT FROM tickets WHERE session_id = OLD.session_id AND status <> 'cancelled'
    ) THEN
        RAISE EXCEPTION 'Сначала отмените действующие билеты на сеанс %', OLD.session_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER prepare_session BEFORE INSERT OR UPDATE ON sessions
    FOR EACH ROW EXECUTE FUNCTION prepare_session();

-- Места с проданными билетами нельзя переносить в другой зал.
CREATE FUNCTION check_seat_move() RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = cinemamax, pg_temp AS $$
BEGIN
    IF NEW.hall_id <> OLD.hall_id AND EXISTS (
        SELECT FROM tickets WHERE seat_id = OLD.seat_id AND status <> 'cancelled'
    ) THEN
        RAISE EXCEPTION 'На место % есть действующие билеты', OLD.seat_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER check_seat_move BEFORE UPDATE OF hall_id ON seats
    FOR EACH ROW EXECUTE FUNCTION check_seat_move();

CREATE FUNCTION check_review() RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = cinemamax, pg_temp AS $$
BEGIN
    IF NEW.created_at > localtimestamp OR NOT EXISTS (
        SELECT FROM tickets t JOIN sessions s USING (session_id)
        WHERE t.ticket_id = NEW.ticket_id AND t.viewer_id = NEW.viewer_id
          AND t.status = 'used' AND s.film_id = NEW.film_id
          AND s.start_time + make_interval(mins => s.film_duration_min) <= NEW.created_at
    ) THEN
        RAISE EXCEPTION 'Для отзыва нужен использованный билет зрителя на завершившийся показ этого фильма';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER check_review BEFORE INSERT OR UPDATE ON reviews
    FOR EACH ROW EXECUTE FUNCTION check_review();

-- Только вставка. Ошибки исправляются компенсирующей операцией.
CREATE FUNCTION apply_loyalty_transaction() RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = cinemamax, pg_temp AS $$
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'История баллов доступна только для добавления';
    END IF;
    IF NEW.created_at > localtimestamp OR
       (NEW.ticket_id IS NOT NULL AND NOT EXISTS (
           SELECT FROM tickets t
           WHERE t.ticket_id = NEW.ticket_id AND t.viewer_id = NEW.viewer_id
             AND CASE NEW.operation
                 WHEN 'accrual' THEN t.status = 'used' AND NEW.points = floor(t.price / 100)
                 WHEN 'redemption' THEN t.status IN ('paid', 'used') AND NEW.points = -t.points_spent
                 WHEN 'correction' THEN t.status = 'cancelled' AND NEW.points = t.points_spent
             END
       )) THEN
        RAISE EXCEPTION 'Операция не соответствует билету или дате';
    END IF;
    -- UPDATE блокирует строку зрителя. CHECK запрещает овердрафт и при одновременных покупках.
    UPDATE viewers SET loyalty_points = loyalty_points + NEW.points WHERE viewer_id = NEW.viewer_id;

    -- При импорте списание может попасть между прежними операциями.
    -- Под блокировкой зрителя проверяем остаток после каждой операции.
    IF NEW.points < 0 AND EXISTS (
        SELECT FROM (
            SELECT sum(points) OVER (ORDER BY created_at, transaction_id) AS balance
            FROM loyalty_transactions
            WHERE viewer_id = NEW.viewer_id
        ) ledger WHERE balance < 0
    ) THEN
        RAISE EXCEPTION 'На дату операции зрителю не хватало баллов' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER loyalty_update_balance AFTER INSERT OR UPDATE OR DELETE ON loyalty_transactions
    FOR EACH ROW EXECUTE FUNCTION apply_loyalty_transaction();

CREATE FUNCTION protect_balance() RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF pg_trigger_depth() = 1 AND NEW.loyalty_points IS DISTINCT FROM
       (CASE WHEN TG_OP = 'INSERT' THEN 0 ELSE OLD.loyalty_points END) THEN
        RAISE EXCEPTION 'Меняйте баланс через журнал операций';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER protect_balance BEFORE INSERT OR UPDATE OF loyalty_points ON viewers
    FOR EACH ROW EXECUTE FUNCTION protect_balance();

CREATE FUNCTION ticket_loyalty() RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = cinemamax, pg_temp AS $$
DECLARE
    show_start TIMESTAMP;
BEGIN
    IF NEW.viewer_id IS NULL OR (TG_OP = 'UPDATE' AND OLD.status = NEW.status) THEN
        RETURN NEW;
    END IF;
    IF NEW.payment_method = 'points' AND NEW.status IN ('paid','used')
       AND (TG_OP = 'INSERT' OR OLD.status = 'booked') THEN
        INSERT INTO loyalty_transactions(viewer_id, ticket_id, operation, points, created_at)
        VALUES (NEW.viewer_id, NEW.ticket_id, 'redemption', -NEW.points_spent, NEW.paid_at);
    ELSIF NEW.status = 'cancelled' AND TG_OP = 'UPDATE' AND OLD.payment_method = 'points' THEN
        INSERT INTO loyalty_transactions(viewer_id, ticket_id, operation, points)
        VALUES (OLD.viewer_id, OLD.ticket_id, 'correction', OLD.points_spent);
    END IF;
    IF NEW.status = 'used' AND NEW.price >= 100 THEN
        SELECT start_time INTO show_start FROM sessions WHERE session_id = NEW.session_id;
        INSERT INTO loyalty_transactions(viewer_id, ticket_id, operation, points, created_at)
        VALUES (NEW.viewer_id, NEW.ticket_id, 'accrual', floor(NEW.price / 100),
                CASE WHEN TG_OP = 'INSERT' THEN show_start ELSE localtimestamp END);
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER ticket_loyalty AFTER INSERT OR UPDATE OF status ON tickets
    FOR EACH ROW EXECUTE FUNCTION ticket_loyalty();
