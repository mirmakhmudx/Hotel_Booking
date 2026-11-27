#!/usr/bin/env bash
# P10 · Runs every experiment of the activity sheet against your own app and writes docs/queue-trace.md
# from YOUR numbers: the email inside the request, the queue, the unbounded burst, the bound, and
# what stopping the worker does. About 90 seconds.
#
# Needs PostgreSQL and Redis running (docker compose up -d) and port 5080 free.
# It EMPTIES the database (migrate:fresh --seed) and the notification queue.
#
#   bash tools/queue-trace.sh          # asks first
#   bash tools/queue-trace.sh --yes

set -uo pipefail

PORT=5080
U="http://127.0.0.1:$PORT"
DOC=docs/queue-trace.md
LOGDIR="${TMPDIR:-/tmp}"
APP_PID=""
WORKER_PID=""

[ -f artisan ] || { echo "Run this from the project folder (the one that contains 'artisan')."; exit 2; }
if curl -s -o /dev/null --max-time 2 "$U/stats"; then
  echo "Something already answers on port $PORT. Stop your 'php artisan serve' (and any hotel:notifications) first."
  exit 2
fi
if [ "${1:-}" != "--yes" ]; then
  printf 'This empties the database in your .env and the notification queue. Continue? [y/N] '
  read -r answer
  case "$answer" in y|Y|yes) ;; *) echo "Nothing was changed."; exit 1 ;; esac
fi

stop_app() {
  [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null
  pkill -f -- "-S 127.0.0.1:$PORT" 2>/dev/null
  APP_PID=""
  for _ in $(seq 1 25); do curl -s -o /dev/null --max-time 1 "$U/stats" || return 0; sleep 0.2; done
}
stop_worker() { [ -n "$WORKER_PID" ] && kill -INT "$WORKER_PID" 2>/dev/null && wait "$WORKER_PID" 2>/dev/null; WORKER_PID=""; }
cleanup() { stop_worker; stop_app; }
trap cleanup EXIT

# start_app ENV...   (for example: start_app HOTEL_QUEUE=none HOTEL_EMAIL_SECONDS=1)
start_app() {
  env "$@" php artisan serve --host=127.0.0.1 --port="$PORT" > "$LOGDIR/hotel-trace-app.log" 2>&1 &
  APP_PID=$!
  for _ in $(seq 1 50); do curl -s -o /dev/null --max-time 1 "$U/stats" && return 0; sleep 0.2; done
  echo "The app did not start:"; cat "$LOGDIR/hotel-trace-app.log"; exit 2
}
# start_worker ARGS... (runs with HOTEL_EMAIL_SECONDS=1, output in $LOGDIR/hotel-trace-worker.log)
start_worker() {
  env HOTEL_EMAIL_SECONDS=1 php artisan hotel:notifications "$@" > "$LOGDIR/hotel-trace-worker.log" 2>&1 &
  WORKER_PID=$!
  sleep 1
}
fresh() {
  php artisan migrate:fresh --seed --force > /dev/null || { echo "migrate:fresh failed: is PostgreSQL running?"; exit 2; }
  php artisan cache:clear > /dev/null || { echo "cache:clear failed: is Redis running?"; exit 2; }
  php artisan hotel:notifications --reset > /dev/null || { echo "The notification queue (Redis) cannot be reached: is Redis running?"; exit 2; }
}
stats() { curl -s "$U/stats"; }

echo "1/5  The email inside the request (HOTEL_QUEUE=none, HOTEL_EMAIL_SECONDS=1): about 30 seconds ..."
fresh
start_app HOTEL_QUEUE=none HOTEL_EMAIL_SECONDS=1
BEFORE=$(php tools/burst.php "$U")
stop_app

echo "2/5  One booking with the queue in front of the sender ..."
fresh
start_app HOTEL_EMAIL_SECONDS=1
ONE=$(curl -s -o /dev/null -w '%{http_code} in %{time_total} s' -X POST -H 'Content-Type: application/json' --data @docs/requests/maya-r7.json "$U/reservations")
ONE_STATS=$(stats)
stop_app

echo "3/5  Unbounded: HOTEL_QUEUE_CAPACITY=10000, worker running ..."
fresh
start_app HOTEL_EMAIL_SECONDS=1 HOTEL_QUEUE_CAPACITY=10000
start_worker
UNBOUNDED=$(php tools/burst.php "$U")
stop_worker
stop_app

echo "4/5  Bounded: capacity 10, worker running, then 12 seconds later ..."
fresh
start_app HOTEL_EMAIL_SECONDS=1
start_worker
BOUNDED=$(php tools/burst.php "$U")
sleep 12
LATER=$(stats)
stop_worker
stop_app

echo "5/5  Stopping the worker: with the drain, then without it ..."
fresh
start_app HOTEL_EMAIL_SECONDS=1
php tools/burst.php "$U" 10 > /dev/null
start_worker
sleep 2.5
stop_worker
DRAIN=$(cat "$LOGDIR/hotel-trace-worker.log")
fresh
php tools/burst.php "$U" 10 > /dev/null
start_worker --no-drain
sleep 2.5
stop_worker
NODRAIN=$(cat "$LOGDIR/hotel-trace-worker.log")
NODRAIN_STATS=$(stats)
stop_app
php artisan hotel:notifications --reset > /dev/null

WHEN=$(date '+%Y-%m-%d %H:%M')
cat > "$DOC" <<DOC_EOF
# The confirmation email, taken out of the request

Measured with \`bash tools/queue-trace.sh\` on $WHEN. The simulated email sender takes one second
(\`HOTEL_EMAIL_SECONDS=1\`), like a real mail server. The burst is \`php tools/burst.php\`: 30 legal
bookings (R7 and R8, one night each, 1 to 15 December), one after another.

PHP note: the sheet's queue lives in the app's memory with a worker thread. \`php artisan serve\` starts
a new PHP process for every request, so here the queue is a Redis list (bounded by one Lua script) and
the worker is its own process, \`php artisan hotel:notifications\`. See ADR-004.

## What the email was costing the guest

\`HOTEL_QUEUE=none\`: the email is sent inside the request, as in P09.

\`\`\`text
$BEFORE
\`\`\`

Every guest waited about a second for a room that was already theirs: the reservation was committed
before the email started.

## With a queue in front of the sender

One booking, same one-second sender, the confirmation handed to the queue:

\`\`\`text
POST /reservations -> $ONE
GET /stats -> $ONE_STATS
\`\`\`

The request no longer waits for the mail server. The email is in the queue (queued 1); the worker sends it later.

## Why an unbounded queue is not the answer

\`HOTEL_QUEUE_CAPACITY=10000\`, one worker sending one email a second:

\`\`\`text
$UNBOUNDED
\`\`\`

Every guest was answered at once, and almost every email is still waiting: nothing refused them.
With a burst of thirty thousand, thirty thousand would wait: the queue grows until Redis runs out of
memory, and then the bookings fail with the emails. The limit would be the machine, not a number we chose.

## With a bound, and counted rejections

Capacity 10 (the default), one worker:

\`\`\`text
$BOUNDED
\`\`\`

About twelve seconds later:

\`\`\`text
GET /stats
$LATER
\`\`\`

All 30 bookings succeeded. The queue never held more than 10; the confirmations that did not fit were
refused and counted (rejected), never waited for. Once the worker caught up, accepted = completed and
queued = 0. A rejected count above zero in normal running means the bound, the worker count or the
sender is wrong, and queued says which.

## What stopping the worker does

Ten confirmations queued, the worker stopped with Ctrl+C after about two seconds. With the drain:

\`\`\`text
$DRAIN
\`\`\`

Without it (\`--no-drain\`):

\`\`\`text
$NODRAIN
GET /stats -> $NODRAIN_STATS
\`\`\`

Without the drain the counters still balance (accepted = completed + queued): nothing is lost yet,
the rest is still in Redis. A drain makes a polite stop owe nobody an email; it is limited by
\`--drain-seconds\` (30), so a queue that is still being filled cannot hang a deploy.

## What this design still loses

- The reservation is in PostgreSQL; the confirmation is only in Redis memory (docker-compose.yml
  starts Redis without saving to disk). If Redis restarts or crashes, every queued confirmation is gone,
  and no counter changes and nothing is logged: the guests have a room and nobody owes them anything
  on record.
- \`kill -9\` of the worker loses the one confirmation it was sending (taken off the queue, never
  completed). That one does show: accepted stays above completed + queued.
- Under a burst, refused confirmations are lost on purpose. They are counted, which is what makes
  the loss visible, not what makes it acceptable.
- The honest fix: write the job into the database in the same transaction as the booking, so the two
  are saved or lost together. That is the transactional outbox, and P17 builds it.
DOC_EOF

echo
echo "Wrote $DOC"
