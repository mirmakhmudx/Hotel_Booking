#!/usr/bin/env bash
# P12 · A second database, and the guest who cannot find her booking: read replica + read-your-writes.
#
# What it adds to the Laravel project (activity sheet P12, Steps 1-6, mapped onto Laravel without Docker):
#   - Step 1  bin/replica.sh: a streaming replica of your .env PostgreSQL on port 5434 (pg_basebackup,
#             replication slot), plus the sheet's `replica` service in docker-compose.yml and db/pg_hba.conf
#   - Step 2  bash bin/replica.sh lag -> docs/replica-lag.md (replay_lag vs bytes_behind)
#   - Step 3  GET /reservations/{id} (the booking page), a second connection `replica`, App\Api\Reads\DatabaseReads:
#             the search's cache miss and the booking page read the replica; a stopped replica -> the primary.
#             Hotel-Read-From: replica|primary
#   - Step 4  App\Api\Reads\ReadYourWrites: cookie hotel-wrote-at after 201/204, her reads go to the primary
#             for HOTEL_READ_YOUR_WRITES_SECONDS (5). openapi.yaml 1.5.0
#   - Step 5  bash bin/replica.sh stop|start|sync|async, results in docs/replica-lag.md
#   - Step 6  docs/adr-006-read-replica.md, the P12 design notes, README
#   Tests: 77 -> 84.
#
# Usage, from the project folder (the one that contains 'artisan'), after p11.sh:
#   bash p12.sh
#   php artisan test
#   bash bin/replica.sh setup
# Undo: git checkout -- . && git clean -fd app tests bin db docs   (careful: clean removes untracked files)
# Works on macOS (bash 3.2) and Linux.
set -euo pipefail
if [ ! -f artisan ] || [ ! -f app/Http/Controllers/HotelApiController.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi
if ! grep -q "IdempotencyStore" app/Http/Controllers/HotelApiController.php; then
  echo "Apply p11.sh first: this script builds on it."
  exit 1
fi
if grep -q "ReadYourWrites" app/Http/Controllers/HotelApiController.php; then
  echo "P12 is already applied (HotelApiController uses ReadYourWrites). Nothing was changed."
  exit 0
fi
FULL=".env.example README.md app/Hotel/Reservations/BookingService.php app/Http/Controllers/HotelApiController.php app/Providers/HotelServiceProvider.php config/database.php config/hotel.php docker-compose.yml docs/openapi.yaml phpunit.xml routes/api.php docs/design-notes.md"
if ! git diff --quiet -- $FULL 2>/dev/null; then
  echo "Some of these files have uncommitted changes. Commit (or stash) them first:"
  git diff --stat -- $FULL
  exit 1
fi
mkdir -p app/Api/Reads bin db docs/requests tests/Feature tests/Unit
cat > .env.example <<'P12_FILE_EOF'
APP_NAME=Laravel
APP_ENV=local
APP_KEY=
APP_DEBUG=true
APP_URL=http://localhost:5080

APP_LOCALE=en
APP_FALLBACK_LOCALE=en
APP_FAKER_LOCALE=en_US

APP_MAINTENANCE_DRIVER=file
# APP_MAINTENANCE_STORE=database

# PHP_CLI_SERVER_WORKERS=4

BCRYPT_ROUNDS=12

LOG_CHANNEL=stack
LOG_STACK=single
LOG_DEPRECATIONS_CHANNEL=null
LOG_LEVEL=debug

# PostgreSQL. With Docker (docker compose up -d) these values work as they are.
# With a PostgreSQL installed on your computer instead: DB_PORT=5432 and your own user, password and database.
DB_CONNECTION=pgsql
DB_HOST=127.0.0.1
DB_PORT=5433
DB_DATABASE=hotel
DB_USERNAME=hotel
DB_PASSWORD=hotel

SESSION_DRIVER=database
SESSION_LIFETIME=120
SESSION_ENCRYPT=false
SESSION_PATH=/
SESSION_DOMAIN=null

BROADCAST_CONNECTION=log
FILESYSTEM_DISK=local
QUEUE_CONNECTION=database

# P08: the search cache and the GET /stats counters. Redis comes with docker compose (service "cache").
# Without Redis: CACHE_STORE=file (works, but it is not what the activity sheet measures).
CACHE_STORE=redis
# CACHE_PREFIX=

MEMCACHED_HOST=127.0.0.1

REDIS_CLIENT=predis   # the PHP package from composer.json; no PHP extension needed
REDIS_HOST=127.0.0.1
REDIS_PASSWORD=null
REDIS_PORT=6379

MAIL_MAILER=log
MAIL_SCHEME=null
MAIL_HOST=127.0.0.1
MAIL_PORT=2525
MAIL_USERNAME=null
MAIL_PASSWORD=null
MAIL_FROM_ADDRESS="hello@example.com"
MAIL_FROM_NAME="${APP_NAME}"

AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
AWS_DEFAULT_REGION=us-east-1
AWS_BUCKET=
AWS_USE_PATH_STYLE_ENDPOINT=false

VITE_APP_NAME="${APP_NAME}"

# Hotel booking app (config/hotel.php)
HOTEL_CACHE=true            # P08: false switches the search cache off, to measure without it
HOTEL_CONCURRENCY=lock      # P09: unprotected | atomic | optimistic | lock
HOTEL_SLOW_STEP=0           # P09: seconds between the check and the save; 1 makes the race happen every time
HOTEL_EMAIL_SECONDS=0       # P10: seconds the simulated email takes; 1 is like a real mail server
HOTEL_QUEUE=redis           # P10: redis (bounded queue + php artisan hotel:notifications) | none (inside the request)
HOTEL_QUEUE_CAPACITY=10     # P10: confirmations that may wait; one that does not fit is refused and counted
HOTEL_REPLICA_PORT=5434     # P12: the read replica (bash bin/replica.sh setup, or the replica service in docker-compose.yml)
HOTEL_READ_YOUR_WRITES_SECONDS=5  # P12: a guest's own reads stay on the primary this long after she writes
P12_FILE_EOF
echo "Wrote .env.example"
cat > README.md <<'P12_FILE_EOF'
# Hotel booking

The course project of the software design practices P03–P12: a small hotel takes bookings on its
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
| P10 | Confirmation emails out of the request: bounded queue in Redis, a worker, four counters | `docs/queue-trace.md`, `docs/adr-004-notification-concurrency.md` |
| P11 | Safe retries: Idempotency-Key claimed in the booking's transaction, 422 for a reused key, retry helper with backoff and jitter | `docs/adr-005-idempotent-booking.md`, `tests/Feature/IdempotentBookingTest.php` |
| P12 | Read replica: GET /reservations/{id}, reads that may be a moment old go to the replica, read-your-writes cookie for 5 s, fallback to the primary | `bin/replica.sh`, `docs/replica-lag.md`, `docs/adr-006-read-replica.md`, `tests/Feature/ReadReplicaTest.php` |

## Start it

You need PHP 8.3+, Composer, and either Docker or a local PostgreSQL (plus Redis for the cache).

```bash
composer install
cp .env.example .env              # matches docker-compose.yml
php artisan key:generate
docker compose up -d              # PostgreSQL 18 on port 5433, Redis 8 on port 6379
php artisan migrate --seed        # tables, rooms R7 and R8, and the no-double-booking constraint
php artisan serve --port=5080     # the API on http://localhost:5080, Swagger UI on http://localhost:5080/docs
php artisan hotel:notifications   # in a second terminal: the worker that sends the confirmation emails
```

Without Docker: in `.env` set `DB_PORT=5432` and your own `DB_USERNAME`, `DB_PASSWORD` and
`DB_DATABASE`; without Redis set `CACHE_STORE=file`.

## The API

| Request | Answer |
|---|---|
| `GET /rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14[&limit=20&after=R7]` | 200 free rooms, page by page |
| `POST /reservations` with `{guestName, guestEmail, room, checkIn, checkOut}` | 201 `{id, status, notificationFailed}`, 409 Unavailable, 400, 503 Busy |
| `DELETE /reservations/R101` | 204, or 404 NotFound |
| `GET /stats` | searches, database queries, cache hits and misses; notifications accepted, rejected, completed, queued |
| `GET /openapi.yaml` | the contract |
| `GET /docs` | Swagger UI: read the contract and try every request in the browser |

Errors are problem details (`application/problem+json`): `title`, `status`, `detail`. Example
bodies are in `docs/requests/`.

## Check it

By hand, step by step with the expected answers: `docs/manual-test-plan.md`.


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
php tools/burst.php              # 30 bookings at once, then GET /stats (P10)
php artisan hotel:forget-keys    # delete idempotency keys older than 24 hours (P11; also scheduled daily)
bash bin/replica.sh setup        # P12: a streaming replica of the .env database on port 5434 (no Docker)
bash bin/replica.sh pause|resume|stop|start|lag|check|sync|async   # P12 experiments
bash tools/queue-trace.sh        # every P10 experiment; writes docs/queue-trace.md (empties the database)
```

The test database (`hotel_booking_test`) is emptied by the tests: never point it at real data.

## Settings

| `.env` | Default | Meaning |
|---|---|---|
| `HOTEL_CACHE` | `true` | `false` switches the search cache off (P08 measurement) |
| `HOTEL_CONCURRENCY` | `lock` | `unprotected`, `atomic`, `optimistic` or `lock` (P09) |
| `HOTEL_SLOW_STEP` | `0` | seconds between the check and the save; `1` makes the race happen every time |
| `HOTEL_EMAIL_SECONDS` | `0` | seconds the simulated email takes; `1` is like a real mail server (P10) |
| `HOTEL_QUEUE` | `redis` | `redis`: bounded queue, sent by `php artisan hotel:notifications`; `none`: inside the request |
| `HOTEL_QUEUE_CAPACITY` | `10` | confirmations that may wait; one that does not fit is refused and counted |
| `HOTEL_REPLICA_PORT` | `5434` | the read replica's port (P12); a replica that is not running only means reads fall back to the primary |
| `HOTEL_REPLICA_CONNECTION` | `replica` | `pgsql` reads everything from the primary (the tests: a replica that is never behind) |
| `HOTEL_READ_YOUR_WRITES_SECONDS` | `5` | how long a guest's own reads stay on the primary after she books or cancels |

Whatever the strategy, the database constraint `reservations_no_double_booking` keeps the rule
(ADR-003); a refused booking answers 409 Unavailable, a room too busy to decide answers 503 Busy.

## Layout

```text
app/Hotel/{Rooms,Reservations,Payments,Notifications}/   the four modules; Internal/ is private
app/Providers/HotelServiceProvider.php                    the wiring: picks the Internal classes
app/Http/, app/Api/, routes/api.php                       the HTTP API, the cache and /stats
app/Console/                                              demo, race, show and the notification worker
database/migrations/                                      tables and the exclusion constraint
docs/                                                     requirements, design notes, ADRs, diagrams
tools/                                                    measure, race-http, api-check, burst, queue-trace
```
P12_FILE_EOF
echo "Wrote README.md"
cat > app/Hotel/Reservations/BookingService.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Hotel\Support\Pause;
use Illuminate\Database\Eloquent\Collection;
use Throwable;

/**
 * Runs each request in the right order: the sequence and activity diagrams as code.
 * Owns the booking rule. Depends only on interfaces and on the public contracts of Rooms and
 * Notifications; the service provider decides which classes to plug in.
 *
 * P09: the check and the save are no longer two steps here. ReservationStore::placeIfFree() does both
 * as one safe step, using the chosen ConcurrencyStrategy; the database has the last word.
 */
final class BookingService
{
    public function __construct(
        private readonly RoomCatalog $rooms,
        private readonly ReservationStore $store,
        private readonly NotificationSender $notifications,
        private readonly Pause $pause,
        private readonly ConcurrencyStrategy $strategy = ConcurrencyStrategy::RowLock,
    ) {
    }

    /**
     * R1 · Search free rooms.
     *
     * @return Collection<int, Room>
     */
    public function findFreeRooms(DateRange $stay): Collection
    {
        return $this->rooms->all()
            ->reject(fn (Room $room): bool => $this->store->hasOverlap($room, $stay))
            ->values();
    }

    /** R2 + R3 + R6 · Book a room: check the dates, check for a clash, save, notify, answer. */
    public function reserve(Guest $guest, Room $room, DateRange $stay): BookingResult
    {
        if (! $stay->isValid()) {
            return BookingResult::invalidDates();
        }

        $reservation = Reservation::place($guest, $room, $stay);

        if (! $this->store->placeIfFree($reservation, $this->strategy, $this->pause)) {
            return BookingResult::unavailable(); // nothing was saved
        }

        // Notifications gets its own message: the five fields it needs, not the Reservation.
        return $this->confirm(new Confirmation(
            $reservation->code,
            (string) $guest->email,
            (string) $room->number,
            $stay->checkIn,
            $stay->checkOut,
        ));
    }

    /** P12 · The guest's booking page: one reservation by its code (R101), Confirmed or Cancelled. */
    public function findReservation(string $reservationCode): ?Reservation
    {
        return $this->store->find($reservationCode);
    }

    /** R4 · Cancel: the reservation changes its own status and stays in the store as history. */
    public function cancel(string $reservationCode): bool
    {
        $reservation = $this->store->find($reservationCode);

        if ($reservation === null || ! $reservation->cancel()) {
            return false;
        }

        $this->store->save($reservation);

        return true;
    }

    /** R6: the booking is already saved, so a failed message must not undo or hide it. */
    private function confirm(Confirmation $confirmation): BookingResult
    {
        try {
            $this->notifications->sendConfirmation($confirmation);
        } catch (Throwable $failure) {
            report($failure);

            return BookingResult::accepted($confirmation->reservationId, notificationFailed: true);
        }

        return BookingResult::accepted($confirmation->reservationId);
    }
}
P12_FILE_EOF
echo "Wrote app/Hotel/Reservations/BookingService.php"
cat > app/Http/Controllers/HotelApiController.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Http\Controllers;

use App\Api\AvailabilityCache;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Reservations\BookingOutcome;
use App\Hotel\Reservations\BookingResult;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\RequestHash;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Http\Problem;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Database\Eloquent\Collection;
use Symfony\Component\HttpFoundation\Response;
use Illuminate\Support\Facades\DB;
use Throwable;

final class HotelApiController extends Controller
{
    private const FIELDS = ['guestName', 'guestEmail', 'room', 'checkIn', 'checkOut'];

    private const BODY_DETAIL = 'The body must be JSON with guestName, guestEmail, room, checkIn and checkOut.';

    private const DATE_DETAIL = 'checkIn and checkOut must be dates such as 2026-11-12.';

    private const STAY_DETAIL = 'checkOut must be after checkIn.';

    private const BUSY_DETAIL = 'Too many bookings for this room at the same moment. Nothing was saved; try again.';

    private const REUSED_DETAIL = 'This key was used for a different request.';

    public function __construct(
        private readonly BookingService $booking,
        private readonly RoomCatalog $rooms,
        private readonly Stats $stats,
        private readonly AvailabilityCache $cache,
        private readonly CountingNotificationSender $notifications,
        private readonly IdempotencyStore $keys,
        private readonly Reads $reads,
        private readonly ReadYourWrites $ownWrites,
    ) {
    }

    /** P08: the four search counters. P10: and the notification queue's four counters next to them. */
    public function stats(): JsonResponse
    {
        return response()->json($this->stats->asArray() + $this->notifications->counts()->asArray());
    }

    public function availability(Request $request): JsonResponse
    {
        $checkIn = self::parseDate($request->query('checkIn'));
        $checkOut = self::parseDate($request->query('checkOut'));

        if ($checkIn === null || $checkOut === null) {
            return Problem::response(400, 'InvalidDates', self::DATE_DETAIL);
        }

        $stay = new DateRange($checkIn, $checkOut);

        if (! $stay->isValid()) {
            return Problem::response(400, 'InvalidDates', self::STAY_DETAIL);
        }

        $limit = $request->query('limit', '20');

        if (! is_string($limit) || preg_match('/^[0-9]{1,3}$/D', $limit) !== 1 || (int) $limit < 1 || (int) $limit > 100) {
            return Problem::response(400, 'InvalidRequest', 'limit must be a whole number from 1 to 100.');
        }

        $after = $request->query('after', '');
        $after = is_string($after) ? $after : '';

        $this->stats->add('searches');

        $useCache = (bool) config('hotel.cache');
        $key = $this->cache->key($checkIn, $checkOut);
        // A hit answers from the copy alone (number and type of each free room): PostgreSQL is not asked at all.
        $free = $useCache ? AvailabilityCache::decodeRooms($this->cache->get($key)) : null;
        $read = null; // P12: which database answered; none when Redis did

        if ($free !== null) {
            $this->stats->add('cacheHits');
        } else {
            // P12: a miss reads the replica - or the primary, for a guest who has just written.
            $read = $this->reads->run($this->ownWrites->choose($request), fn (BookingService $service): Collection => $service->findFreeRooms($stay));
            $free = $read->result;

            if ($useCache) {
                $this->stats->add('cacheMisses');
                $this->cache->set($key, AvailabilityCache::encodeRooms($free));
            }
        }

        $rest = $free
            ->filter(fn (Room $room): bool => strcmp((string) $room->number, $after) > 0)
            ->sortBy(fn (Room $room): string => (string) $room->number, SORT_STRING)
            ->values();
        $page = $rest->take((int) $limit)->values();

        $answer = response()->json([
            'checkIn' => $request->query('checkIn'),
            'checkOut' => $request->query('checkOut'),
            'rooms' => $page->map(fn (Room $room): array => ['number' => $room->number, 'type' => $room->type])->all(),
            'next' => $rest->count() > $page->count() ? $page->last()->number : null,
        ]);

        return $read === null ? $answer : $read->label($answer);
    }

    /**
     * P12: one reservation - the guest's booking page. It reads the replica, except for a guest who
     * has just written: she reads the primary, which certainly has her booking.
     */
    public function show(Request $request, string $id): Response
    {
        $read = $this->reads->run($this->ownWrites->choose($request), function (BookingService $service) use ($id): JsonResponse {
            $found = $service->findReservation($id);

            if ($found === null) {
                return Problem::response(404, 'NotFound', 'There is no reservation ' . $id . '.');
            }

            return response()->json([
                'id' => $found->code,
                'room' => $found->room->number,
                'checkIn' => $found->check_in->toDateString(),
                'checkOut' => $found->check_out->toDateString(),
                'status' => $found->status->value,
            ]);
        });

        return $read->label($read->result);
    }

    public function reserve(Request $request): JsonResponse
    {
        $body = $request->isJson() ? $request->json()->all() : [];

        foreach (self::FIELDS as $field) {
            if (! is_string($body[$field] ?? null) || $body[$field] === '') {
                return Problem::response(400, 'InvalidRequest', self::BODY_DETAIL);
            }
        }

        $checkIn = self::parseDate($body['checkIn']);
        $checkOut = self::parseDate($body['checkOut']);

        if ($checkIn === null || $checkOut === null) {
            return Problem::response(400, 'InvalidDates', self::DATE_DETAIL);
        }

        $room = $this->rooms->all()->first(fn (Room $candidate): bool => $candidate->number === $body['room']);

        if ($room === null) {
            return Problem::response(400, 'UnknownRoom', 'There is no room ' . $body['room'] . '.');
        }

        $guest = Guest::query()->firstOrCreate(
            ['email' => $body['guestEmail']],
            ['name' => $body['guestName']],
        );
        $stay = new DateRange($checkIn, $checkOut);

        // P11: no Idempotency-Key header means exactly the P10 behaviour. Only a request that carries
        // one takes the new path. has(), not header(): an empty header is still a key.
        $answer = $request->headers->has('Idempotency-Key')
            ? $this->inOneTransaction(fn (): JsonResponse => $this->reserveOnce(
                (string) $request->headers->get('Idempotency-Key'),
                RequestHash::of($body['guestName'], $body['guestEmail'], $body['room'], $body['checkIn'], $body['checkOut']),
                $guest,
                $room,
                $stay,
            ))
            : $this->reserveNow($guest, $room, $stay);

        if ($answer->getStatusCode() === 201) {
            $this->cache->invalidate(); // after the booking is committed in PostgreSQL
            $this->ownWrites->remember($answer); // P12: her next reads go to the primary for a while
        }

        return $answer;
    }

    /** P10's booking path, unchanged. */
    private function reserveNow(Guest $guest, Room $room, DateRange $stay): JsonResponse
    {
        try {
            return $this->toHttp($this->booking->reserve($guest, $room, $stay));
        } catch (TooMuchContention) {
            // P09: the room was too busy to decide (lock_timeout, deadlock, or every optimistic attempt lost).
            // Nothing was saved, so the guest may simply try again.
            return Problem::response(503, 'Busy', self::BUSY_DETAIL)->header('Retry-After', '1');
        }
    }

    /**
     * P11 Steps 3-5: claim the key, then book, then write the reservation next to the key - all inside
     * the transaction inOneTransaction() opened, so the key and the booking become real together.
     */
    private function reserveOnce(string $key, string $hash, Guest $guest, Room $room, DateRange $stay): JsonResponse
    {
        // 1. Claim the key. The database decides who was first: a second request with the same key
        //    waits here for the first one's COMMIT, then finds the key taken.
        $claim = $this->keys->claim($key, $hash);

        if (! $claim->claimed) {
            // 2. Seen before. The same request again, or the same key on a different one?
            if ($claim->storedHash !== $hash) {
                return Problem::response(422, 'IdempotencyKeyReused', self::REUSED_DETAIL);
            }

            // The work is not repeated; the answer is. Built the same way as the first time, so the body
            // is the same byte for byte. notificationFailed is false: the booking is long saved.
            return $this->toHttp(BookingResult::accepted((string) $claim->storedReservationCode));
        }

        // 3. A new key: book exactly as P10 does.
        $answer = $this->reserveNow($guest, $room, $stay);

        if ($answer->getStatusCode() === 201) {
            $this->keys->complete($key, (string) $answer->getData(true)['id']); // 4. the key now answers for R101
        } else {
            $this->keys->release($key); // refused or busy: a later attempt must be free to try again
        }

        return $answer;
    }

    /**
     * The unit of work for a keyed booking: one transaction for the key and the booking. The answer
     * decides: a 2xx commits, anything else rolls back - so a refused booking leaves no key behind, and a
     * crash midway leaves neither the key nor the booking.
     *
     * @param  callable(): JsonResponse  $work
     */
    private function inOneTransaction(callable $work): JsonResponse
    {
        DB::beginTransaction();

        try {
            $answer = $work();
        } catch (Throwable $failure) {
            DB::rollBack();

            throw $failure;
        }

        $answer->isSuccessful() ? DB::commit() : DB::rollBack();

        return $answer;
    }

    public function cancel(string $id): Response
    {
        if (! $this->booking->cancel($id)) {
            return Problem::response(404, 'NotFound', 'There is no confirmed reservation ' . $id . '.');
        }

        $this->cache->invalidate(); // after the cancel is saved in PostgreSQL

        // P12: a cancel is a write too: her next reads go to the primary for a while.
        return $this->ownWrites->remember(response()->noContent());
    }

    private function toHttp(BookingResult $result): JsonResponse
    {
        return match ($result->outcome) {
            BookingOutcome::Accepted => response()->json([
                'id' => $result->reservationCode,
                'status' => 'Confirmed',
                'notificationFailed' => $result->notificationFailed,
            ], 201),
            BookingOutcome::Unavailable => Problem::response(409, 'Unavailable', 'The room is booked for at least one night of this stay.'),
            BookingOutcome::InvalidDates => Problem::response(400, 'InvalidDates', self::STAY_DETAIL),
        };
    }

    private static function parseDate(mixed $text): ?string
    {
        if (! is_string($text) || preg_match('/^([0-9]{4})-([0-9]{2})-([0-9]{2})$/D', $text, $parts) !== 1) {
            return null;
        }

        return checkdate((int) $parts[2], (int) $parts[3], (int) $parts[1]) ? $text : null;
    }
}
P12_FILE_EOF
echo "Wrote app/Http/Controllers/HotelApiController.php"
cat > app/Providers/HotelServiceProvider.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Providers;

use App\Api\AvailabilityCache;
use App\Api\Reads\DatabaseReads;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Api\CountingReservationStore;
use App\Api\KeyValueStore;
use App\Api\LaravelKeyValueStore;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\Internal\BoundedQueue;
use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Notifications\Internal\InMemoryBoundedQueue;
use App\Hotel\Notifications\Internal\NoQueueCounts;
use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Notifications\Internal\QueuedNotificationSender;
use App\Hotel\Notifications\Internal\RedisBoundedQueue;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Payments\Internal\SimulatedPaymentService;
use App\Hotel\Payments\PaymentService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\Internal\EloquentReservationStore;
use App\Hotel\Reservations\Internal\PostgresIdempotencyStore;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Rooms\Internal\EloquentRoomCatalog;
use App\Hotel\Rooms\RoomCatalog;
use App\Hotel\Support\NullPause;
use App\Hotel\Support\SleepPause;
use App\Hotel\Support\Pause;
use Illuminate\Contracts\Cache\Repository as CacheRepository;
use Illuminate\Contracts\Redis\Factory as RedisFactory;
use Illuminate\Support\ServiceProvider;

/**
 * The wiring: the one place that chooses the real (internal) classes behind each public contract.
 * To switch to SMS, or to another store, only this file changes.
 */
final class HotelServiceProvider extends ServiceProvider
{
    /** The container name of the sender that really delivers (the worker uses it, or the request when HOTEL_QUEUE=none). */
    public const DELIVERY = 'hotel.notifications.delivery';

    public function register(): void
    {
        // P08: every question to the database is counted for GET /stats (the decorator wraps the real store).
        $this->app->bind(ReservationStore::class, fn ($app): ReservationStore => new CountingReservationStore(
            $app->make(EloquentReservationStore::class),
            $app->make(Stats::class),
        ));
        $this->app->bind(RoomCatalog::class, EloquentRoomCatalog::class);
        // P11: the idempotency keys live in PostgreSQL, on the reservations' connection and transaction.
        $this->app->bind(IdempotencyStore::class, PostgresIdempotencyStore::class);
        // The channel that really delivers a confirmation. Switch to SMS: change this one line.
        $this->app->singleton(self::DELIVERY, fn (): NotificationSender => new EmailNotificationSender((float) config('hotel.email_seconds', 0)));

        // P10: the booking hands its confirmation to a bounded queue; `php artisan hotel:notifications` sends it.
        $this->app->singleton(BoundedQueue::class, fn ($app): BoundedQueue => match ((string) config('hotel.queue', 'redis')) {
            'memory' => new InMemoryBoundedQueue((int) config('hotel.queue_capacity', 10)),
            default => new RedisBoundedQueue($app->make(RedisFactory::class)->connection(), (int) config('hotel.queue_capacity', 10)),
        });
        $this->app->singleton(NotificationSender::class, fn ($app): NotificationSender => config('hotel.queue') === 'none'
            ? $app->make(self::DELIVERY)                               // inside the request (P09)
            : new QueuedNotificationSender($app->make(BoundedQueue::class)));
        $this->app->bind(CountingNotificationSender::class, function ($app): CountingNotificationSender {
            $sender = $app->make(NotificationSender::class);

            return $sender instanceof CountingNotificationSender ? $sender : new NoQueueCounts();
        });
        $this->app->bind(NotificationWorker::class, fn ($app): NotificationWorker => new NotificationWorker(
            $app->make(BoundedQueue::class),
            $app->make(self::DELIVERY),
        ));
        $this->app->bind(PaymentService::class, SimulatedPaymentService::class);
        $this->app->bind(Pause::class, fn (): Pause => (float) config("hotel.slow_step", 0) > 0 ? new SleepPause((float) config("hotel.slow_step")) : new NullPause());
        // P09: HOTEL_CONCURRENCY=unprotected|atomic|optimistic|lock (default lock)
        $this->app->bind(ConcurrencyStrategy::class, fn (): ConcurrencyStrategy => ConcurrencyStrategy::from((string) config('hotel.concurrency', 'lock')));

        // P08: the cache and the counters live in Laravel's cache store (CACHE_STORE in .env).
        $this->app->singleton(KeyValueStore::class, fn ($app): KeyValueStore => new LaravelKeyValueStore($app->make(CacheRepository::class)));
        $this->app->singleton(Stats::class);
        $this->app->singleton(AvailabilityCache::class);

        // P12: reads that may be a moment old go to the replica; a guest who has just written reads the
        // primary for HOTEL_READ_YOUR_WRITES_SECONDS (default 5).
        $this->app->singleton(Reads::class, fn ($app): Reads => new DatabaseReads(
            $app,
            $app->make('db'),
            (string) config('database.default'),
            (string) config('hotel.replica_connection', 'replica'),
        ));
        $this->app->singleton(ReadYourWrites::class, fn (): ReadYourWrites => ReadYourWrites::systemClock((int) config('hotel.read_your_writes_seconds', 5)));
    }
}
P12_FILE_EOF
echo "Wrote app/Providers/HotelServiceProvider.php"
cat > config/database.php <<'P12_FILE_EOF'
<?php

use Illuminate\Support\Str;
use Pdo\Mysql;

return [

    /*
    |--------------------------------------------------------------------------
    | Default Database Connection Name
    |--------------------------------------------------------------------------
    |
    | Here you may specify which of the database connections below you wish
    | to use as your default connection for database operations. This is
    | the connection which will be utilized unless another connection
    | is explicitly specified when you execute a query / statement.
    |
    */

    'default' => env('DB_CONNECTION', 'sqlite'),

    /*
    |--------------------------------------------------------------------------
    | Database Connections
    |--------------------------------------------------------------------------
    |
    | Below are all of the database connections defined for your application.
    | An example configuration is provided for each database system which
    | is supported by Laravel. You're free to add / remove connections.
    |
    */

    'connections' => [

        'sqlite' => [
            'driver' => 'sqlite',
            'url' => env('DB_URL'),
            'database' => env('DB_DATABASE', database_path('database.sqlite')),
            'prefix' => '',
            'foreign_key_constraints' => env('DB_FOREIGN_KEYS', true),
            'busy_timeout' => null,
            'journal_mode' => null,
            'synchronous' => null,
            'transaction_mode' => 'DEFERRED',
        ],

        'mysql' => [
            'driver' => 'mysql',
            'url' => env('DB_URL'),
            'host' => env('DB_HOST', '127.0.0.1'),
            'port' => env('DB_PORT', '3306'),
            'database' => env('DB_DATABASE', 'laravel'),
            'username' => env('DB_USERNAME', 'root'),
            'password' => env('DB_PASSWORD', ''),
            'unix_socket' => env('DB_SOCKET', ''),
            'charset' => env('DB_CHARSET', 'utf8mb4'),
            'collation' => env('DB_COLLATION', 'utf8mb4_unicode_ci'),
            'prefix' => '',
            'prefix_indexes' => true,
            'strict' => true,
            'engine' => null,
            'options' => extension_loaded('pdo_mysql') ? array_filter([
                Mysql::ATTR_SSL_CA => env('MYSQL_ATTR_SSL_CA'),
            ]) : [],
        ],

        'mariadb' => [
            'driver' => 'mariadb',
            'url' => env('DB_URL'),
            'host' => env('DB_HOST', '127.0.0.1'),
            'port' => env('DB_PORT', '3306'),
            'database' => env('DB_DATABASE', 'laravel'),
            'username' => env('DB_USERNAME', 'root'),
            'password' => env('DB_PASSWORD', ''),
            'unix_socket' => env('DB_SOCKET', ''),
            'charset' => env('DB_CHARSET', 'utf8mb4'),
            'collation' => env('DB_COLLATION', 'utf8mb4_unicode_ci'),
            'prefix' => '',
            'prefix_indexes' => true,
            'strict' => true,
            'engine' => null,
            'options' => extension_loaded('pdo_mysql') ? array_filter([
                Mysql::ATTR_SSL_CA => env('MYSQL_ATTR_SSL_CA'),
            ]) : [],
        ],

        'pgsql' => [
            'driver' => 'pgsql',
            'url' => env('DB_URL'),
            'host' => env('DB_HOST', '127.0.0.1'),
            'port' => env('DB_PORT', '5432'),
            'database' => env('DB_DATABASE', 'laravel'),
            'username' => env('DB_USERNAME', 'root'),
            'password' => env('DB_PASSWORD', ''),
            'charset' => env('DB_CHARSET', 'utf8'),
            'prefix' => '',
            'prefix_indexes' => true,
            'search_path' => 'public',
            'sslmode' => env('DB_SSLMODE', 'prefer'),
        ],

        // P12: the same tables on the replica (bin/replica.sh, or the replica service in docker-compose.yml).
        // Same database, user and password as the primary; only the port differs. It connects on the
        // first read, not at boot, so the app starts even while the replica is down.
        'replica' => [
            'driver' => 'pgsql',
            'host' => env('HOTEL_REPLICA_HOST', env('DB_HOST', '127.0.0.1')),
            'port' => env('HOTEL_REPLICA_PORT', '5434'),
            'database' => env('DB_DATABASE', 'laravel'),
            'username' => env('DB_USERNAME', 'root'),
            'password' => env('DB_PASSWORD', ''),
            'charset' => env('DB_CHARSET', 'utf8'),
            'prefix' => '',
            'prefix_indexes' => true,
            'search_path' => 'public',
            'sslmode' => env('DB_SSLMODE', 'prefer'),
            'options' => [PDO::ATTR_TIMEOUT => 2], // a stopped replica is noticed in 2 s, then the primary answers
        ],

        'sqlsrv' => [
            'driver' => 'sqlsrv',
            'url' => env('DB_URL'),
            'host' => env('DB_HOST', 'localhost'),
            'port' => env('DB_PORT', '1433'),
            'database' => env('DB_DATABASE', 'laravel'),
            'username' => env('DB_USERNAME', 'root'),
            'password' => env('DB_PASSWORD', ''),
            'charset' => env('DB_CHARSET', 'utf8'),
            'prefix' => '',
            'prefix_indexes' => true,
            // 'encrypt' => env('DB_ENCRYPT', 'yes'),
            // 'trust_server_certificate' => env('DB_TRUST_SERVER_CERTIFICATE', 'false'),
        ],

    ],

    /*
    |--------------------------------------------------------------------------
    | Migration Repository Table
    |--------------------------------------------------------------------------
    |
    | This table keeps track of all the migrations that have already run for
    | your application. Using this information, we can determine which of
    | the migrations on disk haven't actually been run on the database.
    |
    */

    'migrations' => [
        'table' => 'migrations',
        'update_date_on_publish' => true,
    ],

    /*
    |--------------------------------------------------------------------------
    | Redis Databases
    |--------------------------------------------------------------------------
    |
    | Redis is an open source, fast, and advanced key-value store that also
    | provides a richer body of commands than a typical key-value system
    | such as Memcached. You may define your connection settings here.
    |
    */

    'redis' => [

        'client' => env('REDIS_CLIENT', 'phpredis'),

        'options' => [
            'cluster' => env('REDIS_CLUSTER', 'redis'),
            'prefix' => env('REDIS_PREFIX', Str::slug((string) env('APP_NAME', 'laravel')).'-database-'),
            'persistent' => env('REDIS_PERSISTENT', false),
        ],

        'default' => [
            'url' => env('REDIS_URL'),
            'host' => env('REDIS_HOST', '127.0.0.1'),
            'username' => env('REDIS_USERNAME'),
            'password' => env('REDIS_PASSWORD'),
            'port' => env('REDIS_PORT', '6379'),
            'database' => env('REDIS_DB', '0'),
            'max_retries' => env('REDIS_MAX_RETRIES', 3),
            'backoff_algorithm' => env('REDIS_BACKOFF_ALGORITHM', 'decorrelated_jitter'),
            'backoff_base' => env('REDIS_BACKOFF_BASE', 100),
            'backoff_cap' => env('REDIS_BACKOFF_CAP', 1000),
        ],

        'cache' => [
            'url' => env('REDIS_URL'),
            'host' => env('REDIS_HOST', '127.0.0.1'),
            'username' => env('REDIS_USERNAME'),
            'password' => env('REDIS_PASSWORD'),
            'port' => env('REDIS_PORT', '6379'),
            'database' => env('REDIS_CACHE_DB', '1'),
            'max_retries' => env('REDIS_MAX_RETRIES', 3),
            'backoff_algorithm' => env('REDIS_BACKOFF_ALGORITHM', 'decorrelated_jitter'),
            'backoff_base' => env('REDIS_BACKOFF_BASE', 100),
            'backoff_cap' => env('REDIS_BACKOFF_CAP', 1000),
        ],

    ],

];
P12_FILE_EOF
echo "Wrote config/database.php"
cat > config/hotel.php <<'P12_FILE_EOF'
<?php

return [
    // P08: HOTEL_CACHE=false switches the search cache off, to measure the search without it (Step 1).
    'cache' => (bool) env('HOTEL_CACHE', true),

    // P09: unprotected | atomic | optimistic | lock. The default is the short row-lock transaction.
    'concurrency' => env('HOTEL_CONCURRENCY', 'lock'),

    // P09 Step 1: seconds every booking waits between the check and the save (0 = normal).
    // Only for your own laptop: it makes the race happen on every run.
    'slow_step' => (float) env('HOTEL_SLOW_STEP', 0),

    // P10 Step 1: seconds the simulated email sender takes, like a real mail server (0 = instant).
    'email_seconds' => (float) env('HOTEL_EMAIL_SECONDS', 0),

    // P10: where confirmations go. redis = a bounded queue in Redis, sent by `php artisan hotel:notifications`;
    // none = sent inside the request (the P09 behaviour, the "before" of docs/queue-trace.md);
    // memory = a PHP array, only useful inside one process (the tests).
    'queue' => env('HOTEL_QUEUE', 'redis'),

    // P10 Step 4: how many confirmations may wait. A confirmation that does not fit is refused and counted.
    'queue_capacity' => (int) env('HOTEL_QUEUE_CAPACITY', 10),

    // P12: the connection (config/database.php) that answers reads which may be a moment old.
    // replica = the streaming replica; pgsql = the primary itself, a replica that is never behind
    // (the tests, and a laptop without bin/replica.sh).
    'replica_connection' => env('HOTEL_REPLICA_CONNECTION', 'replica'),

    // P12 Step 4: how long a guest's own reads stay on the primary after she writes. It must be far
    // longer than the lag measured in docs/replica-lag.md.
    'read_your_writes_seconds' => (int) env('HOTEL_READ_YOUR_WRITES_SECONDS', 5),
];
P12_FILE_EOF
echo "Wrote config/hotel.php"
cat > docker-compose.yml <<'P12_FILE_EOF'
# The hotel booking app's database, its replica and the cache. Start: docker compose up -d   Stop: docker compose down
# Host ports: PostgreSQL 5433 (never clashes with a PostgreSQL already installed on your Mac, 5432),
# the P12 replica 5434, Redis 6379. Change them with HOTEL_DB_PORT / HOTEL_REPLICA_PORT / HOTEL_REDIS_PORT.
# The matching .env lines are in .env.example (DB_PORT=5433, DB_DATABASE=hotel, CACHE_STORE=redis).
# Without Docker, bin/replica.sh makes the same replica from a PostgreSQL installed on the laptop.
services:
  db:
    image: postgres:18
    # P12: pg_hba.conf lets the replica in; the slot keeps at most 1 GB of changes for a stopped replica.
    command: postgres -c hba_file=/etc/postgresql/pg_hba.conf -c max_slot_wal_keep_size=1GB
    environment:
      POSTGRES_DB: hotel
      POSTGRES_USER: hotel
      POSTGRES_PASSWORD: hotel       # for your laptop only
    ports:
      - "${HOTEL_DB_PORT:-5433}:5432"
    volumes:
      - ./db/pg_hba.conf:/etc/postgresql/pg_hba.conf:ro   # P12: who may connect, and how
      - hotel-data:/var/lib/postgresql   # the data survives a restart

  # P12: a second PostgreSQL that copies every change db makes, and answers reads only.
  replica:
    image: postgres:18
    user: postgres
    environment:
      PGPASSWORD: hotel
    command:
      - bash
      - -c
      - |
        # The first start only: copy the whole database from db, then keep following it.
        # The tables come from Laravel's migrations, not from an init.sql, so the replication slot
        # (the primary keeps every change the replica has not received yet) is created here.
        if [ ! -s "$$PGDATA/PG_VERSION" ]; then
          until psql -h db -U hotel -d hotel -qc "SELECT pg_create_physical_replication_slot('replica') WHERE NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name = 'replica')" \
                && pg_basebackup -h db -U hotel -D "$$PGDATA" -R -X stream -S replica --checkpoint=fast; do
            echo "waiting for db..."; rm -rf "$$PGDATA"/*; sleep 1
          done
        fi
        exec postgres
    ports:
      - "${HOTEL_REPLICA_PORT:-5434}:5432"
    depends_on:
      - db
    healthcheck:
      test: pg_isready -U hotel -d hotel
      interval: 1s
      retries: 120
    volumes:
      - replica-data:/var/lib/postgresql

  cache:
    image: redis:8
    # Memory only: no snapshot, no append-only file. The search cache holds copies (ADR-002), and the
    # P10 notification queue is in memory on purpose: a Redis restart loses it (ADR-004, P17 fixes that).
    command: ["redis-server", "--save", "", "--appendonly", "no"]
    ports:
      - "${HOTEL_REDIS_PORT:-6379}:6379"

volumes:
  hotel-data:
  replica-data:
P12_FILE_EOF
echo "Wrote docker-compose.yml"
cat > docs/openapi.yaml <<'P12_FILE_EOF'
openapi: 3.1.0
info:
  title: Hotel booking API
  version: 1.5.0
  description: Search free rooms, book a room, cancel a booking. Errors use problem details (RFC 9457).
servers:
  - url: http://localhost:5080
paths:
  /rooms/availability:
    get:
      operationId: findFreeRooms
      summary: The rooms that are free for a stay (R1)
      description: The stay is half-open, check-in day included, check-out day excluded. Rooms come in text order, one page at a time (cursor pagination).
      parameters:
        - { name: checkIn, in: query, required: true, schema: { type: string, format: date }, example: "2026-11-12" }
        - { name: checkOut, in: query, required: true, schema: { type: string, format: date }, example: "2026-11-14" }
        - { name: limit, in: query, required: false, schema: { type: integer, minimum: 1, maximum: 100, default: 20 } }
        - { name: after, in: query, required: false, description: The last room number the client has seen., schema: { type: string }, example: R7 }
      responses:
        "200":
          description: One page of free rooms. next is the cursor for the next page, or null.
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Availability" }
              example: { checkIn: "2026-11-12", checkOut: "2026-11-14", rooms: [{ number: R7, type: Standard }, { number: R8, type: Deluxe }], next: null }
        "400":
          description: InvalidDates or InvalidRequest (bad limit).
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
  /reservations:
    post:
      operationId: reserve
      summary: Book a free room (R2, R3, R6)
      parameters:
        - name: Idempotency-Key
          in: header
          required: false
          schema: { type: string }
          example: k-7f3a
          description: Made by the client once per booking intention and sent unchanged on every attempt. A repeat with the same key and the same body answers the first 201 again and books nothing; without the header the endpoint behaves as before.
      requestBody:
        required: true
        content:
          application/json:
            schema: { $ref: "#/components/schemas/NewReservation" }
            example: { guestName: Maya, guestEmail: maya@example.com, room: R7, checkIn: "2026-11-12", checkOut: "2026-11-14" }
      responses:
        "201":
          description: Booked. notificationFailed is true when the confirmation message could not be sent; the booking stays saved (R6).
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Reservation" }
              example: { id: R101, status: Confirmed, notificationFailed: false }
          headers:
            Set-Cookie:
              description: hotel-wrote-at, for 5 seconds (P12). While a client sends it back, its reads are answered by the primary, so it sees its own change.
              schema: { type: string, example: "hotel-wrote-at=1795759482546; Max-Age=5; path=/; httponly; samesite=lax" }
        "400":
          description: InvalidRequest, InvalidDates or UnknownRoom.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
        "409":
          description: Unavailable. The room is booked for at least one night of this stay.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
        "422":
          description: IdempotencyKeyReused when the Idempotency-Key was already used for a different request.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
              example: { title: IdempotencyKeyReused, status: 422, detail: This key was used for a different request. }
        "503":
          description: Busy. Too many bookings for this room at the same moment (lock timeout, deadlock or every optimistic attempt lost). Nothing was saved; try again after Retry-After seconds.
          headers:
            Retry-After:
              schema: { type: integer }
              example: 1
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
  /reservations/{id}:
    get:
      operationId: getReservation
      summary: One reservation, as the guest's booking page shows it (P12)
      description: Answered by the replica, which may be a moment behind the primary. For 5 seconds after the same client booked or cancelled (the hotel-wrote-at cookie) it is answered by the primary, so a guest always sees her own change. A cancelled reservation answers 200 with status Cancelled here, while DELETE answers it with 404.
      parameters:
        - { name: id, in: path, required: true, schema: { type: string }, example: R101 }
      responses:
        "200":
          description: The reservation, Confirmed or Cancelled.
          headers:
            Hotel-Read-From:
              description: The database that answered, primary or replica. Diagnostic, for watching the replica in the lab; it may change, so do not build on it.
              schema: { type: string, enum: [primary, replica] }
          content:
            application/json:
              schema: { $ref: "#/components/schemas/ReservationDetails" }
              example: { id: R101, room: R7, checkIn: "2026-11-12", checkOut: "2026-11-14", status: Confirmed }
        "404":
          description: NotFound when the database that answered has no reservation with this id. A replica that is behind answers this for a booking made a moment ago.
          headers:
            Hotel-Read-From:
              schema: { type: string, enum: [primary, replica] }
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
              example: { title: NotFound, status: 404, detail: There is no reservation R101. }
    delete:
      operationId: cancel
      summary: Cancel a booking (R4)
      parameters:
        - { name: id, in: path, required: true, schema: { type: string }, example: R101 }
      responses:
        "204":
          description: Cancelled. The reservation is kept as history and no longer blocks the room.
          headers:
            Set-Cookie:
              description: hotel-wrote-at, for 5 seconds (P12), as after a booking.
              schema: { type: string }
        "404":
          description: There is no confirmed reservation with this id.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
  /stats:
    get:
      operationId: getStats
      summary: What the searches cost since the cache was last cleared
      description: Four counters for measuring the search. databaseQueries counts every question the reservation store sends to PostgreSQL.
      responses:
        "200":
          description: The four counters.
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Stats" }
              example: { searches: 1000, databaseQueries: 2000, cacheHits: 0, cacheMisses: 0 }
  /openapi.yaml:
    get:
      operationId: getContract
      summary: This contract
      responses:
        "200":
          description: The OpenAPI document.
          content:
            application/yaml:
              schema: { type: string }
components:
  schemas:
    Room:
      type: object
      required: [number, type]
      properties:
        number: { type: string, example: R7 }
        type:
          type: string
          description: Catalog data from the rooms table, such as Standard or Deluxe. A new type needs no change to the API.
          example: Standard
    Availability:
      type: object
      required: [checkIn, checkOut, rooms, next]
      properties:
        checkIn: { type: string, format: date }
        checkOut: { type: string, format: date }
        rooms: { type: array, items: { $ref: "#/components/schemas/Room" } }
        next: { type: [string, "null"] }
    NewReservation:
      type: object
      required: [guestName, guestEmail, room, checkIn, checkOut]
      properties:
        guestName: { type: string, minLength: 1 }
        guestEmail: { type: string, minLength: 1 }
        room: { type: string, example: R7 }
        checkIn: { type: string, format: date }
        checkOut: { type: string, format: date }
    Reservation:
      type: object
      required: [id, status, notificationFailed]
      properties:
        id: { type: string, example: R101 }
        status: { type: string, enum: [Confirmed] }
        notificationFailed: { type: boolean }
    ReservationDetails:
      type: object
      required: [id, room, checkIn, checkOut, status]
      properties:
        id: { type: string, example: R101 }
        room: { type: string, example: R7 }
        checkIn: { type: string, format: date }
        checkOut: { type: string, format: date }
        status: { type: string, enum: [Confirmed, Cancelled] }
    Problem:
      type: object
      required: [title, status, detail]
      properties:
        title:
          type: string
          enum: [Unavailable, InvalidDates, UnknownRoom, InvalidRequest, NotFound, Busy, IdempotencyKeyReused]
          description: The error's name. Clients compare this value; detail is a sentence for people and may change.
        status: { type: integer, example: 409 }
        detail: { type: string }
    Stats:
      type: object
      required: [searches, databaseQueries, cacheHits, cacheMisses, notificationsAccepted, notificationsRejected, notificationsCompleted, notificationsQueued]
      properties:
        searches: { type: integer, minimum: 0, description: Answers of GET /rooms/availability that reached the search. }
        databaseQueries: { type: integer, minimum: 0, description: Questions the reservation store sent to PostgreSQL. }
        cacheHits: { type: integer, minimum: 0, description: Searches answered from a copy in the cache. }
        cacheMisses: { type: integer, minimum: 0, description: Searches that found no copy and asked PostgreSQL. }
        notificationsAccepted: { type: integer, minimum: 0, description: Confirmation emails the queue took. }
        notificationsRejected: { type: integer, minimum: 0, description: Confirmation emails refused because the queue was full. The booking still succeeded. }
        notificationsCompleted: { type: integer, minimum: 0, description: Confirmation emails the worker has finished sending. }
        notificationsQueued: { type: integer, minimum: 0, description: Confirmation emails waiting right now. }
P12_FILE_EOF
echo "Wrote docs/openapi.yaml"
cat > phpunit.xml <<'P12_FILE_EOF'
<?xml version="1.0" encoding="UTF-8"?>
<phpunit xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
         xsi:noNamespaceSchemaLocation="vendor/phpunit/phpunit/phpunit.xsd"
         bootstrap="vendor/autoload.php"
         colors="true"
>
    <testsuites>
        <testsuite name="Unit">
            <directory>tests/Unit</directory>
        </testsuite>
        <testsuite name="Feature">
            <directory>tests/Feature</directory>
        </testsuite>
    </testsuites>
    <source>
        <include>
            <directory>app</directory>
        </include>
    </source>
    <php>
        <env name="APP_ENV" value="testing"/>
        <env name="APP_MAINTENANCE_DRIVER" value="file"/>
        <env name="BCRYPT_ROUNDS" value="4"/>
        <env name="BROADCAST_CONNECTION" value="null"/>
        <env name="CACHE_STORE" value="array"/>
        <env name="DB_CONNECTION" value="pgsql"/>
        <env name="DB_DATABASE" value="hotel_booking_test"/>
        <env name="DB_URL" value=""/>
        <env name="MAIL_MAILER" value="array"/>
        <env name="QUEUE_CONNECTION" value="sync"/>
        <env name="HOTEL_QUEUE" value="memory"/>
        <env name="HOTEL_REPLICA_CONNECTION" value="pgsql"/>
        <env name="HOTEL_EMAIL_SECONDS" value="0"/>
        <env name="SESSION_DRIVER" value="array"/>
        <env name="PULSE_ENABLED" value="false"/>
        <env name="TELESCOPE_ENABLED" value="false"/>
        <env name="NIGHTWATCH_ENABLED" value="false"/>
    </php>
</phpunit>
P12_FILE_EOF
echo "Wrote phpunit.xml"
cat > routes/api.php <<'P12_FILE_EOF'
<?php

use App\Http\Controllers\HotelApiController;
use Illuminate\Support\Facades\Route;

// P07: the hotel app on HTTP. No /api prefix: the paths are the ones in docs/openapi.yaml.
Route::get('/rooms/availability', [HotelApiController::class, 'availability']);
Route::post('/reservations', [HotelApiController::class, 'reserve']);
Route::get('/reservations/{id}', [HotelApiController::class, 'show']); // P12: the guest's booking page
Route::delete('/reservations/{id}', [HotelApiController::class, 'cancel']);

// P08: what the searches cost (searches, database questions, cache hits and misses).
Route::get('/stats', [HotelApiController::class, 'stats']);

// The contract is served by the app itself, so it cannot drift away from the file in docs/.
Route::get('/openapi.yaml', fn () => response(
    (string) file_get_contents(base_path('docs/openapi.yaml')),
    200,
    ['Content-Type' => 'application/yaml'],
));
P12_FILE_EOF
echo "Wrote routes/api.php"
cat > app/Api/Reads/ReadFrom.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Reads;

/**
 * P12: the two databases a read can go to. The primary takes every write and always has the latest
 * answer; the replica copies the primary a moment later and takes the reads that may be a moment old.
 */
enum ReadFrom: string
{
    case Replica = 'replica';
    case Primary = 'primary';
}
P12_FILE_EOF
echo "Wrote app/Api/Reads/ReadFrom.php"
cat > app/Api/Reads/ReadAnswer.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Reads;

use Symfony\Component\HttpFoundation\Response;

/**
 * P12: what a read answered, and which database actually answered it: the wiring may send a read to
 * the primary when the replica cannot be reached. The result is an HTTP answer (the booking page) or
 * the rows themselves (the search, which still has to cache and page them).
 */
final readonly class ReadAnswer
{
    public const HEADER = 'Hotel-Read-From';

    public function __construct(
        public mixed $result,
        public ReadFrom $readFrom,
    ) {
    }

    /** An answer, with Hotel-Read-From naming the database that answered this read. */
    public function label(Response $response): Response
    {
        $response->headers->set(self::HEADER, $this->readFrom->value);

        return $response;
    }
}
P12_FILE_EOF
echo "Wrote app/Api/Reads/ReadAnswer.php"
cat > app/Api/Reads/Reads.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Reads;

use App\Hotel\Reservations\BookingService;
use Closure;

/**
 * P12: runs one read on the database it is asked for. No transaction, nothing to save.
 * The service provider decides what the two databases are; the tests can give it a replica that is behind.
 */
interface Reads
{
    /** @param  Closure(BookingService): mixed  $work */
    public function run(ReadFrom $wanted, Closure $work): ReadAnswer;
}
P12_FILE_EOF
echo "Wrote app/Api/Reads/Reads.php"
cat > app/Api/Reads/DatabaseReads.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Reads;

use App\Hotel\Reservations\BookingService;
use Closure;
use Illuminate\Contracts\Container\Container;
use Illuminate\Database\DatabaseManager;
use Illuminate\Database\QueryException;

/**
 * P12: one read, on the database the API asked for. No transaction is opened and nothing is saved:
 * a read changes nothing. If the replica fails to answer - stopped, restarting, refusing
 * connections - the read is asked again on the primary, which always has the answer, and
 * Hotel-Read-From says so.
 *
 * Eloquent models ask the default connection, so the read runs with DB::usingConnection(): for the
 * length of this one read the default connection is the replica, then it is put back.
 */
final class DatabaseReads implements Reads
{
    public function __construct(
        private readonly Container $app,
        private readonly DatabaseManager $db,
        private readonly string $primary,
        private readonly string $replica,
    ) {
    }

    public function run(ReadFrom $wanted, Closure $work): ReadAnswer
    {
        if ($wanted === ReadFrom::Replica) {
            try {
                return new ReadAnswer($this->readOn($this->replica, $work), ReadFrom::Replica);
            } catch (QueryException $error) {
                if (! self::cannotAnswer($error)) {
                    throw $error; // anything else is a bug, and is not hidden
                }

                logger()->warning('The replica did not answer (' . $error->getPrevious()?->getMessage() . '); reading from the primary.');
                $this->db->purge($this->replica); // the next read connects again, instead of reusing a dead connection
            }
        }

        return new ReadAnswer($this->readOn($this->primary, $work), ReadFrom::Primary);
    }

    private function readOn(string $connection, Closure $work): mixed
    {
        return $this->db->usingConnection($connection, fn (): mixed => $work($this->app->make(BookingService::class)));
    }

    /**
     * The database could not be reached or stopped mid-query: SQLSTATE class 08 (connection exception),
     * or 57P01-57P03 (shutting down, crashed, not accepting connections yet).
     */
    private static function cannotAnswer(QueryException $error): bool
    {
        $state = (string) $error->getCode();

        return str_starts_with($state, '08') || in_array($state, ['57P01', '57P02', '57P03'], true)
            || str_contains($error->getMessage(), 'Connection refused')
            || str_contains($error->getMessage(), 'server closed the connection');
    }
}
P12_FILE_EOF
echo "Wrote app/Api/Reads/DatabaseReads.php"
cat > app/Api/Reads/ReadYourWrites.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Reads;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Cookie;
use Symfony\Component\HttpFoundation\Response;

/**
 * P12: read your own writes. After a guest books or cancels, her reads go to the primary for a few
 * seconds, because the replica may not have her change yet. Everyone else keeps reading the replica.
 *
 * The note lives in a cookie on the guest's side, not in this process: it comes back with her next
 * request to whichever instance answers it, and it ends with her session - open the site on another
 * device and she is a new reader, like everybody else.
 */
final class ReadYourWrites
{
    public const COOKIE = 'hotel-wrote-at';

    /** Milliseconds since 1970 fit in 15 digits until the year 33658; more digits are not a time this server wrote. */
    private const WHOLE_MS = '/^[0-9]{1,15}$/D';

    /**
     * @param  Closure(): int  $nowMs  the clock, in milliseconds since 1970 - a test moves it by hand
     */
    public function __construct(
        private readonly Closure $nowMs,
        public readonly int $windowSeconds,
    ) {
    }

    public static function systemClock(int $windowSeconds): self
    {
        return new self(static fn (): int => (int) floor(microtime(true) * 1000), $windowSeconds);
    }

    /** Called after a booking or a cancel has been saved on the primary. */
    public function remember(Response $response): Response
    {
        $wroteAtMs = ($this->nowMs)();

        $response->headers->setCookie(Cookie::create(
            self::COOKIE,
            (string) $wroteAtMs,
            time() + $this->windowSeconds, // Max-Age = the window, on the real clock the browser keeps
            '/',
            null,
            false,
            true,   // httponly
            false,
            Cookie::SAMESITE_LAX,
        ));

        return $response;
    }

    /**
     * The primary while her note is younger than the window, the replica otherwise. A note this
     * server cannot read is no note: the worst a forged cookie can do is send its own reads to the primary.
     */
    public function choose(Request $request): ReadFrom
    {
        $text = $request->cookies->get(self::COOKIE);

        if (! is_string($text) || preg_match(self::WHOLE_MS, $text) !== 1) {
            return ReadFrom::Replica;
        }

        $ageMs = ($this->nowMs)() - (int) $text;

        return $ageMs < $this->windowSeconds * 1000 ? ReadFrom::Primary : ReadFrom::Replica;
    }
}
P12_FILE_EOF
echo "Wrote app/Api/Reads/ReadYourWrites.php"
cat > bin/replica.sh <<'P12_FILE_EOF'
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
    pg_ctl_ -o "-p $REPLICA_PORT -k /tmp" -l "$LOG" -w -t 60 start >/dev/null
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
P12_FILE_EOF
echo "Wrote bin/replica.sh"
cat > db/pg_hba.conf <<'P12_FILE_EOF'
# P12: who may connect to the primary in docker-compose.yml, and how. PostgreSQL reads it top to bottom; the first match wins.
# TYPE  DATABASE     USER   ADDRESS  METHOD
local   all          all             trust           # inside the container: the setup scripts
host    all          all    all      scram-sha-256   # the app, psql and the tests, with the password
host    replication  hotel  all      scram-sha-256   # the replica, asking for the stream of changes
P12_FILE_EOF
echo "Wrote db/pg_hba.conf"
cat > docs/adr-006-read-replica.md <<'P12_FILE_EOF'
# ADR-006: reads that may be a moment old go to a replica

## Status
Accepted (P12)

## Context
The hotel app sends every read and every write to one PostgreSQL. Reads far outnumber writes:
every booking is preceded by searches, and every booking page is refreshed. A second PostgreSQL that
copies the first (a streaming replica, `bin/replica.sh` or the `replica` service in
docker-compose.yml) can take the reads - but it copies a moment later. Measured in
docs/replica-lag.md, the replica was about 0.1 ms behind when nothing was happening and up to about
450 ms behind straight after a burst of 200 000 rows. A guest who books and refreshes within that
moment is told her booking does not exist (Step 3 reproduced it by pausing replay: 404,
"There is no reservation R101.", `Hotel-Read-From: replica`).

## Decision
Writes, and every read inside a write, go to the primary: the guest lookup, P09's pre-check and
row lock, P11's idempotency key and the INSERT all run on the default connection, in the booking's
transaction there. The router is never asked inside a booking or a cancel.

Reads that may be a moment old go to the replica (`App\Api\Reads\DatabaseReads`, connection
`replica` in config/database.php):
  - GET /rooms/availability, on a cache miss
  - GET /reservations/{id}

Except for a guest who has just written. A booking (201) or a cancel (204) sets the cookie
`hotel-wrote-at` (milliseconds since 1970, Max-Age 5, httponly, samesite=lax); for 5 seconds after
it, that client's reads go to the primary (`App\Api\Reads\ReadYourWrites`).
`HOTEL_READ_YOUR_WRITES_SECONDS` changes the window. 5 s is about ten times the worst burst measured
and thousands of times the lag of one booking. A cookie the server cannot read (not digits, too long)
is no cookie: the worst a forged one can do is send its own reads to the primary.

If the replica is stopped, restarting or refusing connections (SQLSTATE class 08, or 57P01–57P03),
the read is asked again on the primary and a warning is logged. Every read that reached a database
answers with `Hotel-Read-From: primary` or `replica`; a search Redis answered has none.

The primary does not wait for the replica before it confirms a booking (asynchronous replication).

## Consequences
The replica takes every read except those of guests who wrote in the last five seconds. A guest
always sees her own booking and her own cancel on the device she made them from.

Someone else may see the hotel up to the replica's lag behind. A search that misses the cache
straight after a booking can read the replica before it has the booking and put that answer in
Redis, where it stays for the cache's 30 seconds. The guest who acts on it is refused with 409 by the
primary's exclusion constraint, so the room is never sold twice - she is told late. That cached
answer reaches the guest who booked too: her search with the cookie still asks Redis first. Her
booking page is never cached, so it is always right.

The promise belongs to the device. Maya on her laptop has no cookie and reads the replica like anybody else.

Five seconds is a guess about the future: a replica that falls further behind than that (a long
burst, a replica restarting) breaks the promise again.

A replica that takes the connection and then never answers - frozen, or behind a network that drops
packets silently - is not detected. PHP serves one request per worker, so a read waiting on it holds
a worker the bookings also need. `PDO::ATTR_TIMEOUT => 2` limits only the connect; limiting the wait
of the query itself is a timeout (L06.1), which P12 does not add.

If the primary is lost, bookings the replica had not received yet are lost with it: the guest was
told they were made. A replica for reads does not protect bookings.

## Rejected
Every read on the primary: correct, and the replica does nothing.

Waiting for the replica before confirming (`synchronous_commit = remote_apply`): no read is ever
stale, but every booking waits for a second machine, and while the replica is down no booking is
confirmed at all - Step 5 showed Ali's booking waiting 10 seconds with no answer (`wait_event = SyncRep`),
and then saved after the replica came back without Ali being told. P11's Idempotency-Key is what
makes his retry safe.

Remembering the guest's last write position (the LSN) and using the replica only once it has
replayed that far: precise, and no window to guess. It needs a query to the replica on every read
and the position carried in the cookie; worth it when five seconds is too long or too short to be safe.

Laravel's built-in `read`/`write` connection split with `sticky => true`: it sends every SELECT to the
replica, including the reads inside a booking (the pre-check would read a stale copy), and its
"sticky" lasts only for the rest of the same request, not the guest's next request.
P12_FILE_EOF
echo "Wrote docs/adr-006-read-replica.md"
cat > docs/replica-lag.md <<'P12_FILE_EOF'
# How far behind the replica runs

Measured with `bash bin/replica.sh lag`: PostgreSQL 16, the primary on 5432 and one streaming replica
on 5434 (`bash bin/replica.sh setup`), both on the same machine. Re-run it on your own laptop and
replace the numbers: yours will differ, the pattern will not.

| Moment | replay_lag | bytes_behind |
| --- | --- | --- |
| Nothing happening | 0.1 ms | 0 |
| Straight after inserting 200 000 rows | 181 ms (old) | 30 969 360 |
| One second later | 131 ms | 0 |

Three bursts took 427, 452 and 388 ms until the replica had the last row (measured from the app's
side: the INSERT started, then `SELECT count(*)` on the replica polled until it answered 200 000).

Straight after the burst, replay_lag still showed the lag of the last change the replica had
confirmed, not of the 30 MB it was still applying - so **right after a large write I trust
bytes_behind**: it is a distance between two positions in the same log, and it cannot be stale.
replay_lag is only honest once the replica has confirmed the burst.

So a read sent to the replica within a few hundred milliseconds of a large write can miss it, and a
read within a millisecond or two of a single booking can too.

`now() - pg_last_xact_replay_timestamp()` on the replica is not a lag: it is the time since the last
replayed change, so on a quiet system it grows while the replica is perfectly current.

## When a machine stops (Step 5)

- **Experiment 1 - asynchronous, as built:** `bash bin/replica.sh stop`. `GET /reservations/R101` answered
  200 with `Hotel-Read-From: primary` (the read fell back), and a booking (`docs/requests/nora-r7.json`)
  answered 201 in 0.03 s: bookings never needed the replica. `bash bin/replica.sh start` and it caught up from the slot.
- **Experiment 2 - every commit waits for the replica** (`bash bin/replica.sh sync`: `synchronous_standby_names = '*'`,
  `synchronous_commit = remote_apply`, `sync_state = sync`): a booking answered 201 in 0.03 s while the
  replica ran. With the replica stopped, Ali's booking (`docs/requests/ali-r7.json`, `curl --max-time 10`)
  got **no answer at all: `000 in 10.0 s`**. On the primary `pg_stat_activity` showed `wait_event = SyncRep`
  on the guest's INSERT (Laravel's `firstOrCreate` commits the guest first, so the very first commit hung),
  and Ali had 0 bookings. After `bash bin/replica.sh start` the commit went through: 1 booking that Ali was never told about.
  `bash bin/replica.sh async` put it back: `sync_state = async`.

One single-row commit, timed with psql's `\timing` (both servers on one machine; between two cities
every booking would also wait a network round trip):

| Setting | Time per commit |
| --- | --- |
| Do not wait for the replica | 0.8 – 1.3 ms |
| Wait until the replica has it on disk (`on`) | 1.1 – 1.6 ms |
| Wait until the replica has applied it (`remote_apply`) | 1.4 – 1.7 ms |
P12_FILE_EOF
echo "Wrote docs/replica-lag.md"
cat > docs/requests/ali-r7.json <<'P12_FILE_EOF'
{"guestName":"Ali","guestEmail":"ali@example.com","room":"R7","checkIn":"2026-12-01","checkOut":"2026-12-03"}
P12_FILE_EOF
echo "Wrote docs/requests/ali-r7.json"
cat > docs/requests/maya-r8.json <<'P12_FILE_EOF'
{"guestName":"Maya","guestEmail":"maya@example.com","room":"R8","checkIn":"2026-11-12","checkOut":"2026-11-14"}
P12_FILE_EOF
echo "Wrote docs/requests/maya-r8.json"
cat > docs/requests/nora-r7.json <<'P12_FILE_EOF'
{"guestName":"Nora","guestEmail":"nora@example.com","room":"R7","checkIn":"2026-11-20","checkOut":"2026-11-22"}
P12_FILE_EOF
echo "Wrote docs/requests/nora-r7.json"
cat > docs/requests/nora-r8.json <<'P12_FILE_EOF'
{"guestName":"Nora","guestEmail":"nora@example.com","room":"R8","checkIn":"2026-11-20","checkOut":"2026-11-22"}
P12_FILE_EOF
echo "Wrote docs/requests/nora-r8.json"
cat > tests/Feature/ReadReplicaTest.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Api\Reads\ReadAnswer;
use App\Api\Reads\ReadFrom;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\Internal\InMemoryReservationStore;
use App\Hotel\Rooms\Room;
use Closure;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Illuminate\Testing\TestResponse;
use Tests\TestCase;

/**
 * P12: reads that may be a moment old go to the replica; a guest who has just written reads the
 * primary for five seconds.
 *
 * By default the tests' replica is the primary itself (HOTEL_REPLICA_CONNECTION=pgsql in phpunit.xml):
 * a replica that is never behind, which is what every test before P12 assumes. replicaIsBehind()
 * gives the app a replica that never receives a write - a replica whose replay is paused, as
 * Step 3 pauses the real one with pg_wal_replay_pause().
 */
final class ReadReplicaTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    private const SEARCH = '/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14';

    /** A clock the test moves by hand, in milliseconds since 1970: 12 November 2026, 09:00 UTC. */
    private int $nowMs = 1_794_474_000_000;

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);

        $this->app->instance(ReadYourWrites::class, new ReadYourWrites(fn (): int => $this->nowMs, 5));
    }

    public function test_a_booking_can_be_read_back(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated()->assertJsonPath('id', 'R101');

        $this->read('/reservations/R101')->assertOk()->assertExactJson([
            'id' => 'R101', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14', 'status' => 'Confirmed',
        ]);

        $this->read('/reservations/R999')->assertNotFound()->assertExactJson([
            'title' => 'NotFound', 'status' => 404, 'detail' => 'There is no reservation R999.',
        ]);
    }

    public function test_a_guest_sees_her_own_booking_while_the_replica_is_behind(): void
    {
        $this->replicaIsBehind();
        $booked = $this->postJson('/reservations', self::MAYA);

        $page = $this->read('/reservations/R101', after: $booked);

        $this->assertSame(200, $page->status(), 'in Step 3 this is 404: the replica does not have it yet');
        $this->assertSame('primary', $this->answeredBy($page));
    }

    public function test_someone_who_has_not_written_reads_the_replica(): void
    {
        $this->replicaIsBehind();
        $this->postJson('/reservations', self::MAYA);

        // No cookie: Omar, or Maya on her laptop. The replica answers, and it is truthfully behind.
        $page = $this->read('/reservations/R101');

        $page->assertNotFound();
        $this->assertSame('replica', $this->answeredBy($page));
    }

    public function test_her_reads_go_back_to_the_replica_when_the_window_ends(): void
    {
        $this->replicaIsBehind();
        $booked = $this->postJson('/reservations', self::MAYA);

        $this->nowMs += 4_900;
        $this->assertSame('primary', $this->answeredBy($this->read('/reservations/R101', after: $booked)));

        $this->nowMs += 200; // 5.1 s after the booking: the window has ended
        $this->assertSame('replica', $this->answeredBy($this->read('/reservations/R101', after: $booked)));
    }

    public function test_a_cancel_sets_the_cookie_and_a_search_names_the_database_only_on_a_miss(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated();
        $cancelled = $this->deleteJson('/reservations/R101')->assertNoContent();

        $this->assertNotNull($this->cookieOf($cancelled), 'a cancel is a write too');
        // Her cancel, read straight away: from the primary, and still there as history.
        $page = $this->read('/reservations/R101', after: $cancelled);
        $page->assertOk()->assertJsonPath('status', 'Cancelled');
        $this->assertSame('primary', $this->answeredBy($page));

        $miss = $this->read(self::SEARCH);
        $this->assertSame('replica', $this->answeredBy($miss));

        $hit = $this->read(self::SEARCH); // Redis answered: no database did
        $this->assertFalse($hit->headers->has(ReadAnswer::HEADER));
    }

    public function test_a_stopped_replica_does_not_stop_the_app(): void
    {
        // The real replica connection, on a port where nothing listens: a replica that is stopped.
        config(['hotel.replica_connection' => 'replica', 'database.connections.replica.port' => '1']);
        DB::purge('replica');
        $this->postJson('/reservations', self::MAYA)->assertCreated();

        $page = $this->read('/reservations/R101');

        $page->assertOk()->assertJsonPath('id', 'R101');
        $this->assertSame('primary', $this->answeredBy($page));
        $this->assertSame('primary', $this->answeredBy($this->read(self::SEARCH)));
    }

    /** The replica never receives a write: its own empty store. The primary is the real database. */
    private function replicaIsBehind(): void
    {
        $this->app->instance(Reads::class, new class($this->app) implements Reads
        {
            private readonly InMemoryReservationStore $replica;

            public function __construct(private readonly \Illuminate\Contracts\Container\Container $app)
            {
                $this->replica = new InMemoryReservationStore();
            }

            public function run(ReadFrom $wanted, Closure $work): ReadAnswer
            {
                // A list in memory always answers, so the database asked for is the one that answered.
                $service = $wanted === ReadFrom::Primary
                    ? $this->app->make(BookingService::class)
                    : $this->app->make(BookingService::class, ['store' => $this->replica]);

                return new ReadAnswer($work($service), $wanted);
            }
        });
    }

    /**
     * A GET that sends back the cookie an earlier answer set, the way a browser would. The test's own
     * cookie jar is emptied first, so the only cookie this GET carries is the one taken from $after.
     */
    private function read(string $path, ?TestResponse $after = null): TestResponse
    {
        $this->defaultCookies = [];
        $this->unencryptedCookies = [];
        $cookie = $after === null ? null : $this->cookieOf($after);

        if ($cookie !== null) {
            $this->withUnencryptedCookie(ReadYourWrites::COOKIE, $cookie);
        }

        return $this->withCredentials()->getJson($path); // getJson() sends cookies only "with credentials"
    }

    private function cookieOf(TestResponse $response): ?string
    {
        foreach ($response->baseResponse->headers->getCookies() as $cookie) {
            if ($cookie->getName() === ReadYourWrites::COOKIE) {
                return $cookie->getValue();
            }
        }

        return null;
    }

    private function answeredBy(TestResponse $response): ?string
    {
        return $response->headers->get(ReadAnswer::HEADER);
    }
}
P12_FILE_EOF
echo "Wrote tests/Feature/ReadReplicaTest.php"
cat > tests/Unit/ReadYourWritesTest.php <<'P12_FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Api\Reads\ReadFrom;
use App\Api\Reads\ReadYourWrites;
use Illuminate\Http\Request;
use Illuminate\Http\Response;
use PHPUnit\Framework\TestCase;

/** P12: the router reads one cookie and one clock. A cookie it cannot read is no cookie. */
final class ReadYourWritesTest extends TestCase
{
    public function test_the_cookie_names_the_write_time_and_only_a_readable_young_one_sends_reads_to_the_primary(): void
    {
        $now = 1_794_474_000_000;
        $router = new ReadYourWrites(fn (): int => $now, 5);

        $cookie = $router->remember(new Response())->headers->getCookies()[0];
        $this->assertSame(['hotel-wrote-at', '1794474000000', 5, true, 'lax'], [
            $cookie->getName(), $cookie->getValue(), $cookie->getMaxAge(), $cookie->isHttpOnly(), $cookie->getSameSite(),
        ]);

        $ask = fn (?string $value): ReadFrom => $router->choose(Request::create('/reservations/R101', cookies: $value === null ? [] : ['hotel-wrote-at' => $value]));

        $this->assertSame(ReadFrom::Replica, $ask(null));
        $this->assertSame(ReadFrom::Primary, $ask((string) ($now - 4_999)));
        $this->assertSame(ReadFrom::Replica, $ask((string) ($now - 5_000)));
        foreach (['', '+5', ' 5', '1_0', 'abc', '1.5', str_repeat('9', 16), str_repeat('9', 4000)] as $forged) {
            $this->assertSame(ReadFrom::Replica, $ask($forged), 'forged cookie: ' . substr($forged, 0, 20));
        }
    }
}
P12_FILE_EOF
echo "Wrote tests/Unit/ReadYourWritesTest.php"
cat >> docs/design-notes.md <<'P12_FILE_EOF'

# P12 design notes

## Before
- One PostgreSQL takes every read and every write. A search that misses Redis, and every booking, compete for it.
- There is no booking page: the API can book and cancel a reservation, not show one.

## Step 1 · The replica, the Laravel/Mac way
- No Docker on the laptop: `bash bin/replica.sh setup` copies the `.env` database once with
  `pg_basebackup -R -X stream -C -S replica` into `~/hotel-replica` and starts it on **port 5434**
  (5432 is the primary on the Mac, 5433 is the primary in docker-compose.yml). `-C -S replica` creates
  the replication slot that `db/init.sql` creates in the sheet; our tables come from migrations, so
  there is no init.sql. `max_slot_wal_keep_size = 1GB` is set with ALTER SYSTEM.
- docker-compose.yml has the sheet's `replica` service too (host port 5434), with `db/pg_hba.conf`.
- `bash bin/replica.sh check`: `streaming | async`, `t`, `cannot execute INSERT in a read-only transaction`.

## Step 3 · Read from the replica
- A second connection `replica` in config/database.php (same database, user and password; `HOTEL_REPLICA_PORT`).
- `App\Api\Reads\DatabaseReads::run()` runs one read with `DB::usingConnection('replica', ...)`: no transaction,
  nothing saved. A `QueryException` with SQLSTATE 08xxx / 57P01-57P03 means the replica did not answer: the
  read is asked again on the primary. Anything else is a bug and is thrown.
- `GET /reservations/{id}` (`HotelApiController::show`, `BookingService::findReservation`) and the search's
  cache miss go through it. `Hotel-Read-From: replica|primary` says who answered.
- Why the refresh said 404 when the booking existed: the booking was committed on the primary, but the
  replica had not replayed it yet (replay paused), and the replica answers truthfully about the rows it has.
- Tests: the replica is the primary itself (`HOTEL_REPLICA_CONNECTION=pgsql` in phpunit.xml) unless a test
  calls `replicaIsBehind()`, which gives the reads an empty in-memory store - a replica whose replay is paused.

## Step 4 · Read your writes
- `App\Api\Reads\ReadYourWrites`: `remember()` after a 201 and after a 204 sets `hotel-wrote-at`;
  `choose()` answers Primary while the cookie is younger than `HOTEL_READ_YOUR_WRITES_SECONDS` (5), Replica otherwise.
  The clock is injected (milliseconds), so a test moves time by hand: 4.9 s → primary, 5.1 s → replica.
- The routes are in the `api` group, which has no EncryptCookies middleware: the cookie is the plain number.
- The router is asked only for the two reads, never inside a booking: Laravel's `read`/`write` split with
  `sticky` was rejected (ADR-006) because it would send the booking's own pre-check to the replica.
- Over real HTTP with replay paused: booking R101 → 201 + cookie; without the cookie 404 from the replica; with
  it 200 from the primary; six seconds later 404 from the replica again; after resume 200 from the replica.
- openapi.yaml 1.5.0 (1.4.0 was taken by P11): `getReservation`, `ReservationDetails`, `Hotel-Read-From`, the Set-Cookie on 201 and 204.

## Step 5 · When a machine stops
- Stopped replica: reads fall back to the primary, bookings carry on (201 in 0.03 s).
- `synchronous_commit = remote_apply` and a stopped replica: the booking hangs on `SyncRep`, curl gives up after 10 s,
  the row appears only when the replica returns. `bash bin/replica.sh async` puts it back. Both in docs/replica-lag.md.

## After
- Tests: 84 green (77 + 6 in tests/Feature/ReadReplicaTest.php + 1 in tests/Unit/ReadYourWritesTest.php).
  The sheet's four: A_booking_can_be_read_back, A_guest_sees_her_own_booking_while_the_replica_is_behind,
  Someone_who_has_not_written_reads_the_replica, Her_reads_go_back_to_the_replica_when_the_window_ends;
  plus a cancel sets the cookie / a cached search has no Hotel-Read-From, and a stopped replica does not stop the app.
- Decision: docs/adr-006-read-replica.md.
P12_FILE_EOF
echo "Added the P12 section to docs/design-notes.md"
chmod +x bin/replica.sh

echo
echo "P12 is in place. Next:"
echo "  php artisan test             # 84 tests"
echo "  bash bin/replica.sh setup    # the replica on port 5434: streaming | async, t, read-only error"
echo "  bash bin/replica.sh lag      # your own numbers for docs/replica-lag.md"
echo "Without the replica the app still works: every read falls back to the primary (Hotel-Read-From: primary)."
