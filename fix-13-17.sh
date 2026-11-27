#!/usr/bin/env bash
# Fixes 13-17 (after fix-1 ... fix-6-12).
#
# 13 · README.md: the default Laravel README (with a broken UTF-16 line at the end) is replaced by the
#      project's own: what each practice added, how to start it, the API, how to check it.
# 14 · Laravel leftovers removed: tests/Unit/ExampleTest.php, tests/Feature/ExampleTest.php,
#      resources/views/welcome.blade.php. GET / now answers a small JSON pointer to /openapi.yaml.
#      (app/Models/User.php stays: config/auth.php and the sessions table still use it.)
# 15 · .env.testing.example: no APP_KEY committed any more (php artisan key:generate --env=testing),
#      values match docker compose, with notes for a local PostgreSQL. Your own .env.testing is NOT touched.
# 16 · History is NOT rewritten (it is already on GitHub). Optional, asked at the end: local tags
#      p03 ... p09 on the commits that finished each practice, so the "uodate" commits are easy to place.
# 17 · Nothing generated: docs/l03-notes.md, l04-notes.md, l05-notes.md are your own lecture answers.
#
# Usage, from the project folder (the one that contains 'artisan'):
#   bash fix-13-17.sh
# Undo: git checkout -- . && git checkout HEAD -- tests/Unit/ExampleTest.php tests/Feature/ExampleTest.php resources/views/welcome.blade.php

set -euo pipefail

if [ ! -f artisan ] || [ ! -f routes/web.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi

CHANGED="README.md routes/web.php .env.testing.example docs/design-notes.md"
if ! git diff --quiet -- $CHANGED 2>/dev/null; then
  echo "Some of these files have uncommitted changes. Commit (fix-1 ... fix-6-12) or stash them first:"
  git diff --stat -- $CHANGED
  exit 1
fi

cat > README.md <<'FILE_EOF'
# Hotel booking

The course project of the software design practices P03–P10: a small hotel takes bookings on its
website and at the reception desk, and one room never has two guests on the same night.

Built with PHP 8.3 and Laravel 13 instead of the six languages of the activity sheets; every
practice's requirements are mapped onto Laravel (see `docs/design-notes.md`, "Laravel mapping").

| Practice | What it added | Where to look |
|---|---|---|
| P03 | Requirements R1–R5, five UML diagrams, version 1 of the app | `docs/requirements.md`, `docs/diagrams.drawio` |
| P04 | Interfaces, in-memory store, SMS sender, rule R6, tests with fakes | `tests/Unit/BookingServiceWithFakesTest.php` |
| P05 | Quality scenarios S1–S6, four bounded contexts | `docs/quality-scenarios.md`, `docs/contexts.md` |
| P06 | Four modules (Rooms, Reservations, Payments, Notifications), border tests | `app/Hotel/`, `docs/adr-001-modular-monolith.md` |
| P07 | HTTP API on port 5080, PostgreSQL, OpenAPI contract | `docs/openapi.yaml`, `docs/api-check.md`, `docs/capacity.md` |
| P08 | GET /stats, cache-aside search in Redis, invalidation | `docs/cache-experiment.md`, `docs/adr-002-cache-availability.md` |
| P09 | The double-booking race reproduced and repaired in the database | `docs/interleaving.md`, `docs/adr-003-booking-concurrency.md` |

## Start it

You need PHP 8.3+, Composer, and either Docker or a local PostgreSQL (plus Redis for the cache).

```bash
composer install
cp .env.example .env              # matches docker-compose.yml
php artisan key:generate
docker compose up -d              # PostgreSQL 18 on port 5433, Redis 8 on port 6379
php artisan migrate --seed        # tables, rooms R7 and R8, and the no-double-booking constraint
php artisan serve --port=5080     # the API on http://localhost:5080
```

Without Docker: in `.env` set `DB_PORT=5432` and your own `DB_USERNAME`, `DB_PASSWORD` and
`DB_DATABASE`; without Redis set `CACHE_STORE=file`.

## The API

| Request | Answer |
|---|---|
| `GET /rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14[&limit=20&after=R7]` | 200 free rooms, page by page |
| `POST /reservations` with `{guestName, guestEmail, room, checkIn, checkOut}` | 201 `{id, status, notificationFailed}`, 409 Unavailable, 400, 503 Busy |
| `DELETE /reservations/R101` | 204, or 404 NotFound |
| `GET /stats` | searches, database queries, cache hits and misses |
| `GET /openapi.yaml` | the contract |

Errors are problem details (`application/problem+json`): `title`, `status`, `detail`. Example
bodies are in `docs/requests/`.

## Check it

```bash
cp .env.testing.example .env.testing && php artisan key:generate --env=testing   # once
php artisan test                 # every test, including real two-process races
bash check.sh                    # 31 API checks against the running app (empties the database)
bash tools/api-check.sh          # the ten requests of docs/api-check.md with the restart check
php artisan hotel:demo           # the nine P03 demo lines (in memory)
php artisan hotel:demo --race    # two guests at once, in memory: "Only one guest has R7."
php artisan hotel:race --pairs=100   # 100 real races against PostgreSQL (deletes all reservations)
php tools/race-http.php [http://localhost:5081]   # two HTTP bookings at the same moment
php tools/measure.php            # 1,000 searches: average, p95 and what /stats counted
php artisan hotel:show R101      # one reservation (R5)
```

The test database (`hotel_booking_test`) is emptied by the tests: never point it at real data.

## Settings

| `.env` | Default | Meaning |
|---|---|---|
| `HOTEL_CACHE` | `true` | `false` switches the search cache off (P08 measurement) |
| `HOTEL_CONCURRENCY` | `lock` | `unprotected`, `atomic`, `optimistic` or `lock` (P09) |
| `HOTEL_SLOW_STEP` | `0` | seconds between the check and the save; `1` makes the race happen every time |

Whatever the strategy, the database constraint `reservations_no_double_booking` keeps the rule
(ADR-003); a refused booking answers 409 Unavailable, a room too busy to decide answers 503 Busy.

## Layout

```text
app/Hotel/{Rooms,Reservations,Payments,Notifications}/   the four modules; Internal/ is private
app/Providers/HotelServiceProvider.php                    the wiring: picks the Internal classes
app/Http/, app/Api/, routes/api.php                       the HTTP API, the cache and /stats
app/Console/                                              demo, race and show commands
database/migrations/                                      tables and the exclusion constraint
docs/                                                     requirements, design notes, ADRs, diagrams
tools/                                                    measure, race-http, api-check
```
FILE_EOF
echo "Wrote README.md"

cat > routes/web.php <<'FILE_EOF'
<?php

use Illuminate\Support\Facades\Route;

// The hotel app is an HTTP API (routes/api.php). The front page only says where the contract is.
Route::get('/', fn () => response()->json([
    'app' => 'Hotel booking API',
    'contract' => url('/openapi.yaml'),
    'endpoints' => ['GET /rooms/availability', 'POST /reservations', 'DELETE /reservations/{id}', 'GET /stats'],
]));
FILE_EOF
echo "Wrote routes/web.php"

cat > .env.testing.example <<'FILE_EOF'
# Settings for `php artisan test` (phpunit.xml sets APP_ENV=testing, so Laravel reads .env.testing).
# Copy it once:   cp .env.testing.example .env.testing
# Then give it its own key:   php artisan key:generate --env=testing
# The test database must exist and is emptied by the tests: never point it at your real data.
#   Docker:            docker compose exec db createdb -U hotel hotel_booking_test
#   Local PostgreSQL:  createdb hotel_booking_test   (and change DB_PORT, DB_USERNAME, DB_PASSWORD below)
APP_NAME=Laravel
APP_ENV=testing
APP_KEY=
APP_DEBUG=true
APP_URL=http://localhost:5080

LOG_CHANNEL=stack
LOG_STACK=single
LOG_LEVEL=debug

DB_CONNECTION=pgsql
DB_HOST=127.0.0.1
DB_PORT=5433
DB_DATABASE=hotel_booking_test
DB_USERNAME=hotel
DB_PASSWORD=hotel

# phpunit.xml already sets these for the test process; the race tests' child processes read them here.
CACHE_STORE=array
SESSION_DRIVER=array
QUEUE_CONNECTION=sync
MAIL_MAILER=array
FILE_EOF
echo "Wrote .env.testing.example"

for f in tests/Unit/ExampleTest.php tests/Feature/ExampleTest.php resources/views/welcome.blade.php; do
  if [ -f "$f" ]; then
    git rm -q "$f" 2>/dev/null || rm -f "$f"
    echo "Removed $f"
  fi
done

if [ -f docs/design-notes.md ] && ! grep -q "## Fixes 13-17 after P09" docs/design-notes.md; then
  cat >> docs/design-notes.md <<'EOF'

## Fixes 13-17 after P09
- README.md: the project's own (practices, start, API, checks), instead of the Laravel default.
- Removed the Laravel example tests and the welcome page; GET / answers a JSON pointer to /openapi.yaml.
- .env.testing.example has no APP_KEY any more: `php artisan key:generate --env=testing` makes one.
- Tests: 62 green (the 64 after fix-6-12, minus the two Laravel example tests).
EOF
  echo "  updated docs/design-notes.md"
fi

echo
echo "Done with 13-15. Check:  php artisan test   (62 green: the two Laravel example tests are gone)"

# ---- 16 · optional tags ----
echo
echo "16 · Local tags for the practices (nothing is rewritten; push them later with: git push --tags)"
echo "     p03=a980cdc  p04=b31008d  p05=5710faf  p06=28e4a69  p07=e4898f4  p08=afae735  p09=HEAD (your fixes 1-12)"
printf 'Create these tags now? [y/N] '
read -r answer || answer=""
case "$answer" in
  y|Y|yes)
    for pair in p03:a980cdc p04:b31008d p05:5710faf p06:28e4a69 p07:e4898f4 p08:afae735 p09:HEAD; do
      tag="${pair%%:*}"; commit="${pair#*:}"
      if git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
        echo "  $tag already exists, unchanged"
      elif git cat-file -e "$commit^{commit}" 2>/dev/null; then
        git tag -a "$tag" "$commit" -m "End of $tag" && echo "  tagged $tag -> $(git rev-parse --short "$commit")"
      else
        echo "  $commit is not in this repository: $tag skipped"
      fi
    done
    ;;
  *) echo "No tags." ;;
esac
