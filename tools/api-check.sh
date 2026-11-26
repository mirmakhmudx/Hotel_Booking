#!/usr/bin/env bash
# P07 Step 8: the requests of docs/api-check.md, run for you, with the restart check.
# It starts its own copy of the app, compares every answer with the expected one EXACTLY,
# stops the app, starts it again, and checks that the booking is still there.
# Then it writes ✓ / ✗ into docs/api-check.md and the result into docs/design-notes.md.
#
# Usage, from the project folder, with PostgreSQL (and Redis, if CACHE_STORE=redis) running:
#   bash tools/api-check.sh          # asks first: it empties the database (migrate:fresh --seed)
#   bash tools/api-check.sh --yes    # no question
# Stop your own `php artisan serve` first: the tool needs the port (PORT=5080 by default).

set -uo pipefail

PORT="${PORT:-5080}"
U="http://127.0.0.1:$PORT"
DOC=docs/api-check.md
NOTES=docs/design-notes.md
LOG="${TMPDIR:-/tmp}/hotel-api-check-serve.log"
SERVER_PID=""

if [ ! -f artisan ] || [ ! -f "$DOC" ]; then
  echo "Run this from the project folder (the one that contains 'artisan' and $DOC)."
  exit 2
fi

if curl -s -o /dev/null --max-time 2 "$U/stats"; then
  echo "Something already answers on port $PORT. Stop your 'php artisan serve' first (Ctrl+C), or run with PORT=5090."
  exit 2
fi

if [ "${1:-}" != "--yes" ]; then
  printf 'This empties the database in your .env (php artisan migrate:fresh --seed). Continue? [y/N] '
  read -r answer
  case "$answer" in y|Y|yes) ;; *) echo "Nothing was changed."; exit 1 ;; esac
fi

start_app() {
  php artisan serve --host=127.0.0.1 --port="$PORT" > "$LOG" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 50); do
    curl -s -o /dev/null --max-time 1 "$U/stats" && return 0
    sleep 0.2
  done
  echo "The app did not start on $U. Its log:"; cat "$LOG"
  stop_app
  exit 2
}

stop_app() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  pkill -f -- "-S 127.0.0.1:$PORT" 2>/dev/null   # the PHP web server that 'artisan serve' started
  SERVER_PID=""
  for _ in $(seq 1 25); do
    curl -s -o /dev/null --max-time 1 "$U/stats" || return 0
    sleep 0.2
  done
}

trap stop_app EXIT

echo "Resetting the database ..."
php artisan migrate:fresh --seed --force > /dev/null || { echo "migrate:fresh failed: is PostgreSQL running? Check DB_* in .env."; exit 2; }
php artisan cache:clear > /dev/null || { echo "cache:clear failed: is Redis running? (or set CACHE_STORE=file in .env)"; exit 2; }

MARK=()   # plain array: macOS still ships bash 3.2
PASS=0
FAIL=0
BODY=""
CODE=""

req() { # req METHOD PATH [BODY_FILE]
  local out
  if [ -n "${3:-}" ]; then
    out=$(curl -s -w $'\n%{http_code}' -X "$1" -H "Content-Type: application/json" --data "@$3" "$U$2")
  else
    out=$(curl -s -w $'\n%{http_code}' -X "$1" "$U$2")
  fi
  CODE="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
  [ "$BODY" = "$CODE" ] && BODY=""
}

check() { # check N WANT_CODE WANT_BODY
  if [ "$CODE" = "$2" ] && [ "$BODY" = "$3" ]; then
    MARK[$1]="✓"; PASS=$((PASS + 1)); echo "✓ $1  $CODE $BODY"
  else
    MARK[$1]="✗"; FAIL=$((FAIL + 1)); echo "✗ $1  got $CODE $BODY"; echo "     want $2 $3"
  fi
}

SEARCH="/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
BOTH='{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}],"next":null}'
ONLY_R8='{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}'

start_app
echo "App started on $U"
echo

req GET "$SEARCH";                                          check 1 200 "$BOTH"
req POST /reservations docs/requests/maya-r7.json;          check 2 201 '{"id":"R101","status":"Confirmed","notificationFailed":false}'
req POST /reservations docs/requests/omar-r7.json;          check 3 409 '{"title":"Unavailable","status":409,"detail":"The room is booked for at least one night of this stay."}'
req POST /reservations docs/requests/omar-r8.json;          check 4 400 '{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}'
req GET "$SEARCH";                                          check 5 200 "$ONLY_R8"
req DELETE /reservations/R101;                              check 6 204 ''
req DELETE /reservations/R101;                              check 7 404 '{"title":"NotFound","status":404,"detail":"There is no confirmed reservation R101."}'
req POST /reservations docs/requests/maya-r7.json;          check 8 201 '{"id":"R102","status":"Confirmed","notificationFailed":false}'

echo
echo "Restart: stopping the app ..."
stop_app
if curl -s -o /dev/null --max-time 1 "$U/stats"; then
  echo "The app did not stop."; MARK[9]="✗"; FAIL=$((FAIL + 1))
else
  start_app
  MARK[9]="✓"; PASS=$((PASS + 1)); echo "✓ 9  stopped and started again, the app listens on $U"
fi
req GET "$SEARCH";                                          check 10 200 "$ONLY_R8"

ROWS=$(php -r '
require "vendor/autoload.php";
$app = require "bootstrap/app.php";
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
foreach (Illuminate\Support\Facades\DB::table("reservations")->orderBy("id")->get() as $r) {
    echo "R" . (100 + $r->id) . " room_id=" . $r->room_id . " " . $r->check_in . " to " . $r->check_out . " " . $r->status . "\n";
}')
echo
echo "Rows in the reservations table:"
echo "$ROWS"
WANT_ROWS=$'R101 room_id=1 2026-11-12 to 2026-11-14 Cancelled\nR102 room_id=1 2026-11-12 to 2026-11-14 Confirmed'
if [ "$ROWS" = "$WANT_ROWS" ]; then DB_OK="✓"; PASS=$((PASS + 1)); else DB_OK="✗"; FAIL=$((FAIL + 1)); fi
echo "$DB_OK the two rows (R101 Cancelled, R102 Confirmed)"

# ---- write the marks into docs/api-check.md ----
MARKS=""
for n in 1 2 3 4 5 6 7 8 9 10; do MARKS="$MARKS$n=${MARK[$n]:-✗};"; done
WHEN=$(date '+%Y-%m-%d %H:%M')
MARKS="$MARKS" perl -i -pe '
  BEGIN { for my $pair (split /;/, $ENV{MARKS}) { my ($k, $v) = split /=/, $pair, 2; $m{$k} = $v; } }
  if (/^\| (\d+) \|/ && exists $m{$1}) { my $mark = $m{$1}; s/\|[^|]*\|\s*$/| $mark |\n/ }
' "$DOC"

RESULT_BLOCK="## Last run (tools/api-check.sh)

$WHEN, against the database in .env (CACHE_STORE=$(php -r 'require "vendor/autoload.php"; $a = require "bootstrap/app.php"; $a->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap(); echo config("cache.default");')): $PASS passed, $FAIL failed.

\`\`\`text
$ROWS
\`\`\`
"
# keep exactly one "Last run" block, at the end of the file
RESULT_BLOCK="$RESULT_BLOCK" perl -0 -i -pe 's/\n+## Last run \(tools\/api-check\.sh\)\n.*\z//s; s/\n*\z/\n\n$ENV{RESULT_BLOCK}/' "$DOC"
echo
echo "Wrote the marks into $DOC"

if [ "$FAIL" = 0 ] && [ -f "$NOTES" ]; then
  LINE="- Restart check: R102 booked, app stopped and started again, the search still shows only R8; the table holds R101 Cancelled and R102 Confirmed (tools/api-check.sh, $WHEN)."
  if grep -q "Restart check (step 8 of docs/api-check.md): TODO" "$NOTES"; then
    LINE="$LINE" perl -i -pe 's/^- Restart check \(step 8 of docs\/api-check\.md\): TODO.*$/$ENV{LINE}/' "$NOTES"
    echo "Filled the restart check in $NOTES"
  fi
fi

echo
echo "Done: $PASS passed, $FAIL failed."
[ "$FAIL" = 0 ]
