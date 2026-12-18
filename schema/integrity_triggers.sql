-- Триггеры целостности

SET search_path TO cinemamax;

-- Сеансы в одном зале не должны пересекаться по времени; сеанс занимает зал на длительность фильма + 15 минут на уборку.
CREATE OR REPLACE FUNCTION trg_check_session_overlap()
RETURNS TRIGGER AS $$
DECLARE
    v_new_end   TIMESTAMP;
    v_conflict  INTEGER;
BEGIN
    IF NEW.status = 'cancelled' THEN
        RETURN NEW;
    END IF;

    SELECT NEW.start_time + make_interval(mins => f.duration_min + 15)
      INTO v_new_end
      FROM films f
     WHERE f.film_id = NEW.film_id;

    SELECT s.session_id
      INTO v_conflict
      FROM sessions s
      JOIN films f ON f.film_id = s.film_id
     WHERE s.hall_id    = NEW.hall_id
       AND s.session_id <> NEW.session_id
       AND s.status     <> 'cancelled'
       AND s.start_time < v_new_end
       AND NEW.start_time < s.start_time + make_interval(mins => f.duration_min + 15)
     LIMIT 1;

    IF v_conflict IS NOT NULL THEN
        RAISE EXCEPTION 'Сеанс пересекается по времени с сеансом % в том же зале', v_conflict;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER sessions_no_overlap
    BEFORE INSERT OR UPDATE OF film_id, hall_id, start_time, status ON sessions
    FOR EACH ROW EXECUTE FUNCTION trg_check_session_overlap();


-- Место в билете должно находиться в том зале, где идет сеанс.
CREATE OR REPLACE FUNCTION trg_check_ticket_seat_hall()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM sessions s
          JOIN seats    st ON st.hall_id = s.hall_id
         WHERE s.session_id = NEW.session_id
           AND st.seat_id   = NEW.seat_id
    ) THEN
        RAISE EXCEPTION 'Место % не относится к залу сеанса %', NEW.seat_id, NEW.session_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER tickets_seat_in_hall
    BEFORE INSERT OR UPDATE OF session_id, seat_id ON tickets
    FOR EACH ROW EXECUTE FUNCTION trg_check_ticket_seat_hall();


-- Баланс баллов зрителя пересчитывается при каждой операции лояльности. Если баллов не хватает, CHECK (loyalty_points >= 0) отклонит списание.
CREATE OR REPLACE FUNCTION trg_apply_loyalty_transaction()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE viewers
       SET loyalty_points = loyalty_points + NEW.points
     WHERE viewer_id = NEW.viewer_id;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER loyalty_update_balance
    AFTER INSERT ON loyalty_transactions
    FOR EACH ROW EXECUTE FUNCTION trg_apply_loyalty_transaction();
