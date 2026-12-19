cd "$(dirname "$0")"

cat \
    schema/base.sql \
    schema/tickets.sql \
    schema/loyaltyreviews.sql \
    schema/popcorn_bar.sql \
    schema/schedule_management.sql \
    schema/integrity_triggers.sql \
    procedures.sql \
    views.sql \
    data.sql \
    > cinemamax_full.sql

echo "Готово: cinemamax_full.sql"
