#!/usr/bin/env bash
# Hotel booking: runs every API check and prints PASS / FAIL.
#
# Usage (from the project folder, with `php artisan serve --port=5080` running in another terminal):
#   bash check.sh
#
# WARNING: it runs `php artisan migrate:fresh --seed` first, so the database is emptied.
# Set NORESET=1 to skip that (then ids may not start at R101 and some checks will fail).

U="${U:-http://localhost:5080}"
PASS=0
FAIL=0
BODY=""
CODE=""

if [ ! -f artisan ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi

# req METHOD URL [JSON_BODY]  ->  sets BODY and CODE
req() {
  local method="$1" url="$2" data="$3" out
  if [ -n "$data" ]; then
    out=$(curl -s -w $'\n%{http_code}' -X "$method" -H "Content-Type: application/json" --data "$data" "$url")
  else
    out=$(curl -s -w $'\n%{http_code}' -X "$method" "$url")
  fi
  CODE="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
}

# expect NAME EXPECTED_CODE [SUBSTRING_IN_BODY ...]
expect() {
  local name="$1" want="$2"
  shift 2
  local ok=1 why=""
  if [ "$CODE" != "$want" ]; then
    ok=0
    why="status $CODE, expected $want"
  fi
  for sub in "$@"; do
    if [[ "$BODY" != *"$sub"* ]]; then
      ok=0
      why="$why; body does not contain: $sub"
    fi
  done
  if [ "$ok" = 1 ]; then
    PASS=$((PASS + 1))
    echo "PASS  $name"
  else
    FAIL=$((FAIL + 1))
    echo "FAIL  $name  ($why)"
    echo "      got: $BODY"
  fi
}

book() { # book NAME EMAIL ROOM CHECKIN CHECKOUT
  req POST "$U/reservations" "{\"guestName\":\"$1\",\"guestEmail\":\"$2\",\"room\":\"$3\",\"checkIn\":\"$4\",\"checkOut\":\"$5\"}"
}

search() { # search CHECKIN CHECKOUT [extra query]
  req GET "$U/rooms/availability?checkIn=$1&checkOut=$2$3"
}

# ---------- setup ----------
req GET "$U/stats"
if [ "$CODE" != "200" ]; then
  echo "The app does not answer at $U (status $CODE). Start it: php artisan serve --port=5080"
  exit 2
fi

if [ -z "$NORESET" ]; then
  echo "Resetting the database (migrate:fresh --seed) ..."
  php artisan migrate:fresh --seed --force > /dev/null || { echo "migrate failed"; exit 2; }
fi
php artisan cache:clear > /dev/null

echo
echo "== Main flow (docs/api-check.md 1-7) =="
search 2026-11-12 2026-11-14
expect "1 search: R7 and R8 free" 200 '"rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}]' '"next":null'

book Maya maya@example.com R7 2026-11-12 2026-11-14
expect "2 Maya books R7 12-14" 201 '"id":"R101"' '"status":"Confirmed"' '"notificationFailed":false'

book Omar omar@example.com R7 2026-11-13 2026-11-15
expect "3 Omar R7 13-15 is Unavailable" 409 '"title":"Unavailable"' '"status":409'

book Omar omar@example.com R8 2026-11-15 2026-11-15
expect "4 Omar R8 15-15 is InvalidDates" 400 '"title":"InvalidDates"' 'checkOut must be after checkIn.'

search 2026-11-12 2026-11-14
expect "5 search again: only R8 (cache invalidated by the booking)" 200 '"rooms":[{"number":"R8","type":"Deluxe"}]'

echo
echo "== R5: view by id =="
shown=$(php artisan hotel:show R101 2>&1)
if [[ "$shown" == *"R101: Maya, R7, 12 November - 14 November, Confirmed"* ]]; then
  PASS=$((PASS + 1)); echo "PASS  hotel:show R101"
else
  FAIL=$((FAIL + 1)); echo "FAIL  hotel:show R101"; echo "      got: $shown"
fi

echo
echo "== R3 more examples =="
book Nora nora@example.com R7 2026-11-14 2026-11-16
expect "Nora R7 14-16 is accepted (check-out day is free)" 201 '"id":"R102"'

book A a@example.com R8 2026-11-20 2026-11-22
expect "R8 20-22 accepted" 201
book B b@example.com R8 2026-11-22 2026-11-24
expect "R8 22-24 accepted (no shared night)" 201
book C c@example.com R8 2026-11-21 2026-11-23
expect "R8 21-23 is Unavailable (shared night 21)" 409 '"title":"Unavailable"'

echo
echo "== R4: cancel =="
req DELETE "$U/reservations/R101"
expect "6 DELETE R101" 204
req DELETE "$U/reservations/R101"
expect "7 DELETE R101 again" 404 '"title":"NotFound"' 'There is no confirmed reservation R101.'
search 2026-11-12 2026-11-14
expect "R7 is free again for 12-14 after the cancel" 200 '{"number":"R7","type":"Standard"}'
book Maya maya@example.com R7 2026-11-12 2026-11-14
expect "rebooking the cancelled stay works" 201

echo
echo "== GET /rooms/availability: bad input =="
req GET "$U/rooms/availability"
expect "no parameters" 400 '"title":"InvalidDates"'
search 2026-13-45 2026-11-14
expect "impossible date 2026-13-45" 400 '"title":"InvalidDates"'
search 2026-11-14 2026-11-12
expect "checkOut before checkIn" 400 '"title":"InvalidDates"' 'checkOut must be after checkIn.'
search 2026-11-12 2026-11-14 "&limit=0"
expect "limit=0" 400 '"title":"InvalidRequest"'
search 2026-11-12 2026-11-14 "&limit=101"
expect "limit=101" 400 '"title":"InvalidRequest"'
search 2026-11-12 2026-11-14 "&limit=abc"
expect "limit=abc" 400 '"title":"InvalidRequest"'

echo
echo "== Pagination (use dates when both rooms are free) =="
search 2026-12-10 2026-12-12 "&limit=1"
expect "limit=1: first page is R7" 200 '"rooms":[{"number":"R7","type":"Standard"}]' '"next":"R7"'
search 2026-12-10 2026-12-12 "&limit=1&after=R7"
expect "limit=1&after=R7: second page is R8" 200 '"rooms":[{"number":"R8","type":"Deluxe"}]' '"next":null'

echo
echo "== POST /reservations: bad input =="
book X x@example.com R99 2026-11-12 2026-11-14
expect "unknown room R99" 400 '"title":"UnknownRoom"' 'There is no room R99.'
req POST "$U/reservations" '{"guestName":"X"}'
expect "missing fields" 400 '"title":"InvalidRequest"'
req POST "$U/reservations" 'this is not json'
expect "body is not JSON" 400 '"title":"InvalidRequest"'
book X x@example.com R7 12-11-2026 2026-11-14
expect "date in the wrong format" 400 '"title":"InvalidDates"'

echo
echo "== Contract =="
req GET "$U/openapi.yaml"
expect "GET /openapi.yaml" 200 'openapi: 3.1.0'

echo
echo "== Cache and /stats (P08) =="
php artisan cache:clear > /dev/null
req GET "$U/stats"
expect "stats start at zero" 200 '"searches":0' '"cacheHits":0' '"cacheMisses":0'
search 2026-12-01 2026-12-03 > /dev/null
search 2026-12-01 2026-12-03 > /dev/null
search 2026-12-01 2026-12-03 > /dev/null
req GET "$U/stats"
expect "3 searches: 1 miss, 2 hits (if this fails, check HOTEL_CACHE in .env)" 200 '"searches":3' '"cacheHits":2' '"cacheMisses":1'

book Zed zed@example.com R7 2026-12-01 2026-12-03
expect "book R7 1-3 Dec" 201
search 2026-12-01 2026-12-03
expect "search after the booking is fresh: only R8" 200 '"rooms":[{"number":"R8","type":"Deluxe"}]'

echo
echo "Done: $PASS passed, $FAIL failed."
[ "$FAIL" = 0 ]
