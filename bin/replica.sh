#!/usr/bin/env bash
# P12: a second PostgreSQL on this laptop that copies the first one (a streaming read replica),
# without Docker. The sheet does the same with a `replica` service in docker-compose.yml.
#
#   bash bin/replica.sh setup     copy the primary once (pg_basebackup) and start following it
#   bash bin/replica.sh check     Step 1's three checks: streaming | async, t, read-only error
#   bash bin/replica.sh lag       Step 2: replay_lag and bytes_behind, quiet / after a burst / 1 s later
#   bash bin/replica.sh pause     Step 3: stop replaying (the replica falls behind on purpose)
#   bash bin/replica.sh resume    ... and catch up again
#   bash bin/replica.sh stop      Step 5: the replica machine stops
#   bash bin/replica.sh start     ... and comes back
#   bash bin/replica.sh sync      Step 5, experiment 2: every commit waits for the replica
#   bash bin/replica.sh async     ... and back to not waiting (how P12 leaves the hotel)
#   bash bin/replica.sh psql      a psql on the replica
#   bash bin/replica.sh remove    stop it, delete its copy and the slot on the primary
#
# The primary is the database in .env (DB_HOST, DB_PORT, DB_USERNAME, DB_PASSWORD, DB_DATABASE).
# The replica listens on HOTEL_REPLICA_PORT (default 5434: 5432 is the primary on the Mac and
# 5433 is the primary in docker-compose.yml) and keeps its files in HOTEL_REPLICA_DIR (default ~/hotel-replica).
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
REPLICA_PORT=${HOTEL_REPLICA_PORT:-$(env_value HOTEL_REPLICA_PORT 5434)}
REPLICA_DIR=${HOTEL_REPLICA_DIR:-$HOME/hotel-replica}
LOG="$REPLICA_DIR.log"
SLOT=replica

export PGOPTIONS="-c client_min_messages=warning"  # no NOTICE lines in the output

primary() { psql -X -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_DATABASE" "$@"; }
replica() { psql -X -h 127.0.0.1 -p "$REPLICA_PORT" -U "$DB_USERNAME" -d "$DB_DATABASE" "$@"; }

# The replica must run the same major version as the primary: find that version's programs.
bin_dir() {
    local major dir
    major=$(primary -tAc "SELECT current_setting('server_version_num')::int / 10000")
    for dir in "/opt/homebrew/opt/postgresql@$major/bin" "/usr/local/opt/postgresql@$major/bin" \
               "/Applications/Postgres.app/Contents/Versions/$major/bin" "/usr/lib/postgresql/$major/bin" \
               "/Library/PostgreSQL/$major/bin"; do
        [ -x "$dir/pg_ctl" ] && { echo "$dir"; return; }
    done
    if command -v pg_ctl >/dev/null && pg_ctl --version | grep -q " $major\."; then
        dirname "$(command -v pg_ctl)"; return
    fi
    echo "No pg_ctl for PostgreSQL $major found. Install it (brew install postgresql@$major) or add its bin folder to PATH." >&2
    exit 1
}

now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }

pg_ctl_() { "$(bin_dir)/pg_ctl" -D "$REPLICA_DIR" "$@"; }

start() {
    # P12b: a replica must allow at least as many prepared transactions as the primary, or it stops replaying.
    pg_ctl_ -o "-p $REPLICA_PORT -k /tmp -c max_prepared_transactions=10" -l "$LOG" -w -t 60 start >/dev/null
    echo "Replica running on port $REPLICA_PORT (log: $LOG)."
}

case "${1:-}" in
setup)
    if [ -e "$REPLICA_DIR" ]; then
        echo "$REPLICA_DIR already exists. Run 'bash bin/replica.sh remove' first for a fresh copy." >&2
        exit 1
    fi
    BIN=$(bin_dir)
    # At most 1 GB of log is kept for a replica that is stopped (the sheet's max_slot_wal_keep_size).
    primary -qc "ALTER SYSTEM SET max_slot_wal_keep_size = '1GB'" -c "SELECT pg_reload_conf()" >/dev/null
    # A slot left by an earlier copy would make -C fail; an inactive one is safe to drop.
    primary -qc "SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots WHERE slot_name = '$SLOT' AND NOT active" >/dev/null
    # -R: write standby.signal and primary_conninfo, so it starts as a replica of this primary.
    # -C -S replica: create the replication slot on the primary: it keeps every change the replica has not received.
    "$BIN/pg_basebackup" -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -D "$REPLICA_DIR" -R -X stream -C -S "$SLOT" --checkpoint=fast
    # Debian/Ubuntu keep the configuration outside the data folder, so the copy has none: give it a minimal one.
    [ -f "$REPLICA_DIR/postgresql.conf" ] || printf "hot_standby = on\n" > "$REPLICA_DIR/postgresql.conf"
    [ -f "$REPLICA_DIR/pg_hba.conf" ] || printf "local all all trust\nhost all all 127.0.0.1/32 scram-sha-256\nhost all all ::1/128 scram-sha-256\n" > "$REPLICA_DIR/pg_hba.conf"
    [ -f "$REPLICA_DIR/pg_ident.conf" ] || : > "$REPLICA_DIR/pg_ident.conf"
    chmod 700 "$REPLICA_DIR"
    start
    "$0" check
    ;;
start) start ;;
stop) pg_ctl_ -m fast -w stop >/dev/null; echo "Replica stopped." ;;
check)
    echo "1. On the primary - the replica is streaming:"
    primary -c "SELECT client_addr, state, sync_state FROM pg_stat_replication"
    echo "2. On the replica - it is a replica:"
    replica -c "SELECT pg_is_in_recovery()"
    echo "3. On the replica - it refuses to write:"
    replica -c "INSERT INTO rooms (number, type) VALUES ('R9', 'Suite')" 2>&1 | sed -n 1p || true
    ;;
lag)
    q="SELECT replay_lag, pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn) AS bytes_behind FROM pg_stat_replication"
    echo "-- 1. Nothing is happening"; primary -c "$q"
    primary -qc "DROP TABLE IF EXISTS lag_test" -c "CREATE TABLE lag_test (id int, note text)"
    echo "-- 3. Straight after the burst"
    primary -qc "INSERT INTO lag_test SELECT g, repeat('x', 100) FROM generate_series(1, 200000) g" -c "$q"
    sleep 1
    echo "-- 3. One second later"; primary -c "$q"
    # How long until the replica has the last row of a burst (the sheet's 96 / 52 / 105 ms).
    for run in 1 2 3; do
        primary -qc "TRUNCATE lag_test"
        started=$(now_ms)
        primary -qc "INSERT INTO lag_test SELECT g, repeat('x', 100) FROM generate_series(1, 200000) g"
        until [ "$(replica -tAc "SELECT count(*) FROM lag_test")" = 200000 ]; do :; done
        ended=$(now_ms)
        echo "Burst $run: the replica had the last row after $(( ended - started )) ms"
    done
    primary -qc "DROP TABLE lag_test"
    ;;
pause) replica -c "SELECT pg_wal_replay_pause()" >/dev/null; echo "Replay paused: the replica is behind until 'resume'." ;;
resume) replica -c "SELECT pg_wal_replay_resume()" >/dev/null; echo "Replay resumed." ;;
sync)
    primary -qc "ALTER SYSTEM SET synchronous_standby_names = '*'" -c "ALTER SYSTEM SET synchronous_commit = 'remote_apply'" -c "SELECT pg_reload_conf()" >/dev/null
    sleep 1; primary -c "SELECT state, sync_state FROM pg_stat_replication"
    ;;
async)
    primary -qc "ALTER SYSTEM RESET synchronous_standby_names" -c "ALTER SYSTEM RESET synchronous_commit" -c "SELECT pg_reload_conf()" >/dev/null
    sleep 1; primary -c "SELECT sync_state FROM pg_stat_replication"
    ;;
psql) shift; replica "$@" ;;
remove)
    [ -f "$REPLICA_DIR/postmaster.pid" ] && pg_ctl_ -m fast -w stop >/dev/null || true
    rm -rf "$REPLICA_DIR" "$LOG"
    primary -qc "SELECT pg_drop_replication_slot('$SLOT') FROM pg_replication_slots WHERE slot_name = '$SLOT'" >/dev/null
    echo "Replica removed."
    ;;
*) sed -n '2,17p' "$0"; exit 1 ;;
esac
