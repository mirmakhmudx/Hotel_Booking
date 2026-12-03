#!/usr/bin/env bash
# P12b: the payments database on this laptop, without Docker. The sheet adds a `payments` service to
# docker-compose.yml; here it is a second database, hotel_payments, on the PostgreSQL you already run.
# It is still a different database: it has its own tables, and it commits on its own.
#
#   bash bin/payments.sh setup      max_prepared_transactions = 10 (restarts PostgreSQL once, and the
#                                   replica with it), creates hotel_payments and hotel_payments_test
#                                   from db/payments.sql
#   bash bin/payments.sh check      Step 1's checks: 10 three times, four accounts, decisions = 0
#   bash bin/payments.sh prepared   the promises still waiting, on every database of the server
#   bash bin/payments.sh balances   the four guests' cards and the card company's charges (P12c)
#   bash bin/payments.sh stop       the payments database stops answering (Step 3's "docker compose stop payments")
#   bash bin/payments.sh start      ... and answers again
#   bash bin/payments.sh reset      hotel_payments from scratch: the four accounts back to 500/500/500/100
#   bash bin/payments.sh psql       a psql on the payments database (Terminal 3 of the sheet)
#   bash bin/payments.sh hotel      a psql on the hotel database (Terminal 2 of the sheet)
set -euo pipefail

cd "$(dirname "$0")/.."

env_value() { # the value of $1 in .env, or $2
    local line
    line=$(grep -E "^$1=" .env 2>/dev/null | tail -n 1 || true)
    line=${line#*=}; line=${line%\"}; line=${line#\"}
    echo "${line:-$2}"
}

DB_HOST=${DB_HOST:-$(env_value DB_HOST 127.0.0.1)}
DB_PORT=${DB_PORT:-$(env_value DB_PORT 5432)}
DB_USERNAME=${DB_USERNAME:-$(env_value DB_USERNAME postgres)}
DB_DATABASE=${DB_DATABASE:-$(env_value DB_DATABASE hotel_booking)}
export PGPASSWORD=${DB_PASSWORD:-$(env_value DB_PASSWORD postgres)}
PAYMENTS_HOST=${HOTEL_PAYMENTS_HOST:-$(env_value HOTEL_PAYMENTS_HOST "$DB_HOST")}
PAYMENTS_PORT=${HOTEL_PAYMENTS_PORT:-$(env_value HOTEL_PAYMENTS_PORT "$DB_PORT")}
PAYMENTS_DB=${HOTEL_PAYMENTS_DATABASE:-$(env_value HOTEL_PAYMENTS_DATABASE hotel_payments)}
REPLICA_PORT=${HOTEL_REPLICA_PORT:-$(env_value HOTEL_REPLICA_PORT 5434)}
export PGOPTIONS="-c client_min_messages=warning"

hotel() { psql -X -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_DATABASE" "$@"; }
payments_on() { local db=$1; shift; psql -X -h "$PAYMENTS_HOST" -p "$PAYMENTS_PORT" -U "$DB_USERNAME" -d "$db" "$@"; }
payments() { payments_on "$PAYMENTS_DB" "$@"; }
server() { psql -X -h "$PAYMENTS_HOST" -p "$PAYMENTS_PORT" -U "$DB_USERNAME" -d postgres "$@"; }
replica_running() { pg_isready -q -h 127.0.0.1 -p "$REPLICA_PORT" 2>/dev/null; }

wait_for_primary() {
    for _ in $(seq 1 60); do
        hotel -qtAc "SELECT 1" >/dev/null 2>&1 && return 0
        sleep 0.5
    done
    echo "PostgreSQL did not come back on port $DB_PORT within 30 s." >&2
    exit 1
}

# max_prepared_transactions can only change with a restart of the server.
restart_primary() {
    local service datadir major dir
    service=$(brew services list 2>/dev/null | awk '$1 ~ /^postgresql/ && $2 == "started" {print $1; exit}' || true)
    if [ -n "$service" ]; then
        echo "Restarting $service (brew services)..."
        brew services restart "$service" >/dev/null
    else
        datadir=$(hotel -tAc "SHOW data_directory")
        major=$(hotel -tAc "SELECT current_setting('server_version_num')::int / 10000")
        for dir in "/opt/homebrew/opt/postgresql@$major/bin" "/usr/local/opt/postgresql@$major/bin" \
                   "/Applications/Postgres.app/Contents/Versions/$major/bin" "/usr/lib/postgresql/$major/bin"; do
            [ -x "$dir/pg_ctl" ] && break
        done
        echo "Restarting PostgreSQL ($datadir)..."
        if ! "$dir/pg_ctl" -D "$datadir" -m fast -w restart >/dev/null 2>&1; then
            echo "Could not restart PostgreSQL from here. Restart it yourself (Postgres.app: Stop, then Start;" >&2
            echo "Linux: sudo service postgresql restart), then run 'bash bin/payments.sh setup' again." >&2
            exit 1
        fi
    fi
    wait_for_primary
}

create_payments_database() {
    local db=$1
    if [ "$(server -tAc "SELECT count(*) FROM pg_database WHERE datname = '$db'")" = 0 ]; then
        server -qc "CREATE DATABASE $db"
        echo "Created the database $db."
    fi
    if [ "$(payments_on "$db" -tAc "SELECT count(*) FROM pg_tables WHERE tablename = 'accounts'")" = 0 ]; then
        payments_on "$db" -q -v ON_ERROR_STOP=1 -f db/payments.sql
        echo "Loaded db/payments.sql into $db: the accounts are open."
    fi
    # P12c: the card company's columns and its record of charges, on a database made in P12b too.
    payments_on "$db" -q -v ON_ERROR_STOP=1 -f db/payments-p12c.sql
}

case "${1:-}" in
setup)
    if [ "$(hotel -tAc "SHOW max_prepared_transactions")" -lt 10 ]; then
        # The default is 0, which refuses every PREPARE TRANSACTION.
        hotel -qc "ALTER SYSTEM SET max_prepared_transactions = 10"
        had_replica=no
        if replica_running; then had_replica=yes; bash bin/replica.sh stop; fi
        restart_primary
        if [ "$had_replica" = yes ]; then bash bin/replica.sh start; fi
    fi
    create_payments_database "$PAYMENTS_DB"
    create_payments_database "${PAYMENTS_DB}_test"
    "$0" check
    ;;
check)
    echo "max_prepared_transactions - hotel database (port $DB_PORT): $(hotel -tAc "SHOW max_prepared_transactions")"
    if replica_running; then
        echo "max_prepared_transactions - replica (port $REPLICA_PORT): $(psql -X -h 127.0.0.1 -p "$REPLICA_PORT" -U "$DB_USERNAME" -d "$DB_DATABASE" -tAc "SHOW max_prepared_transactions")"
    else
        echo "max_prepared_transactions - replica: not running (bash bin/replica.sh start)"
    fi
    echo "max_prepared_transactions - payments database ($PAYMENTS_DB): $(payments -tAc "SHOW max_prepared_transactions")"
    payments -c "SELECT guest_email, balance FROM accounts WHERE guest_email NOT LIKE 'guest%' ORDER BY guest_email"
    hotel -c "SELECT count(*) AS decisions FROM decisions" 2>/dev/null || echo "There is no decisions table yet: run php artisan migrate."
    ;;
prepared)
    server -c "SELECT gid, database, prepared FROM pg_prepared_xacts ORDER BY prepared"
    ;;
balances)
    payments -c "SELECT guest_email, balance, closed FROM accounts WHERE guest_email NOT LIKE 'guest%' ORDER BY guest_email" \
             -c "SELECT request_id, reservation_id, kind, amount FROM charges ORDER BY reservation_id, request_id"
    ;;
reset)
    if [ "$(server -tAc "SELECT count(*) FROM pg_prepared_xacts WHERE database = '$PAYMENTS_DB'")" != 0 ]; then
        echo "$PAYMENTS_DB still holds a prepared transaction (bash bin/payments.sh prepared). Finish it first." >&2
        exit 1
    fi
    server -qc "DROP DATABASE IF EXISTS $PAYMENTS_DB WITH (FORCE)"
    create_payments_database "$PAYMENTS_DB"
    ;;
stop)
    # It shares a server with the hotel database, so it is not stopped: it stops taking connections, and
    # the ones it has are ended. To the app that is the same thing - a connection that fails (SQLSTATE 08).
    server -qc "ALTER DATABASE $PAYMENTS_DB ALLOW_CONNECTIONS false" \
           -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$PAYMENTS_DB'" >/dev/null
    echo "The payments database ($PAYMENTS_DB) no longer answers."
    ;;
start)
    server -qc "ALTER DATABASE $PAYMENTS_DB ALLOW_CONNECTIONS true"
    echo "The payments database ($PAYMENTS_DB) answers again."
    ;;
psql) shift; payments "$@" ;;
hotel) shift; hotel "$@" ;;
*) sed -n '2,17p' "$0"; exit 1 ;;
esac
