#!/usr/bin/env bash
# P12c: the message broker on this laptop, without Docker - a second Redis, kept apart from the cache:
# the cache may forget, the broker may not. appendfsync always: a note is on disk before Redis says it
# has it. The sheet adds it to docker-compose.yml as the `broker` service.
#
#   bash bin/broker.sh start     start it on HOTEL_BROKER_PORT (default 6381), its files in ~/hotel-broker
#   bash bin/broker.sh stop      stop it (Step 2: "docker compose stop broker")
#   bash bin/broker.sh ping      PONG when it answers
#   bash bin/broker.sh notes     XLEN, XRANGE and XPENDING of the notes stream
#   bash bin/broker.sh cli ...   a redis-cli on the broker
set -euo pipefail

cd "$(dirname "$0")/.."

env_value() { # the value of $1 in .env, or $2
    local line
    line=$(grep -E "^$1=" .env 2>/dev/null | tail -n 1 || true)
    line=${line#*=}; line=${line%%#*}; line=${line%"${line##*[![:space:]]}"}; line=${line%\"}; line=${line#\"}
    echo "${line:-$2}"
}

PORT=${HOTEL_BROKER_PORT:-$(env_value HOTEL_BROKER_PORT 6381)}
DIR=${HOTEL_BROKER_DIR:-$HOME/hotel-broker}

find_program() { # redis-server or redis-cli: on the PATH, or in ~/redis-stable/src (built from source)
    if command -v "$1" >/dev/null 2>&1; then command -v "$1"; return; fi
    for dir in "$HOME/redis-stable/src" /opt/homebrew/bin /usr/local/bin; do
        [ -x "$dir/$1" ] && { echo "$dir/$1"; return; }
    done
    echo "No $1 found. Install Redis (brew install redis) or build it in ~/redis-stable." >&2
    exit 1
}

cli() { "$(find_program redis-cli)" -p "$PORT" "$@"; }

case "${1:-}" in
start)
    if cli ping >/dev/null 2>&1; then echo "The broker already answers on port $PORT."; exit 0; fi
    mkdir -p "$DIR"
    "$(find_program redis-server)" --port "$PORT" --appendonly yes --appendfsync always --dir "$DIR" \
        --daemonize yes --logfile "$DIR/broker.log" >/dev/null
    for _ in $(seq 1 20); do cli ping >/dev/null 2>&1 && break; sleep 0.25; done
    echo "The broker answers on port $PORT: $(cli ping) (files in $DIR)."
    ;;
stop) cli shutdown >/dev/null 2>&1 || true; echo "The broker on port $PORT is stopped." ;;
ping) cli ping ;;
notes)
    echo "XLEN notes: $(cli XLEN notes)"
    cli XRANGE notes - +
    echo "XPENDING notes email:"
    cli XPENDING notes email 2>/dev/null || echo "(no email group yet)"
    ;;
cli) shift; cli "$@" ;;
*) sed -n '2,11p' "$0"; exit 1 ;;
esac
