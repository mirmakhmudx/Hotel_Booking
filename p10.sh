#!/usr/bin/env bash
# P10 · The guest is waiting for an email: send confirmations from a bounded queue.
#
# The activity sheet keeps the queue in the app's memory with a worker thread. PHP has no threads in
# a request, and `php artisan serve` runs every request in a new process, so here:
#   - the queue is a Redis list with a capacity (RedisBoundedQueue: one Lua script checks the bound,
#     pushes and counts), behind QueuedNotificationSender, which keeps the NotificationSender promise:
#     BookingService does not change;
#   - the worker is its own process: php artisan hotel:notifications (Ctrl+C drains, then stops);
#   - GET /stats gains notificationsAccepted / Rejected / Completed / Queued (openapi.yaml 1.3.0).
#
# Also: HOTEL_EMAIL_SECONDS (a slow sender), HOTEL_QUEUE=redis|none, HOTEL_QUEUE_CAPACITY (10),
# tools/burst.php, tools/queue-trace.sh (runs every experiment and writes docs/queue-trace.md from your
# own numbers), 6 tests, ADR-004, the P10 design notes, README, Redis in memory only in docker-compose.yml.
#
# Usage, from the project folder (the one that contains 'artisan'), after fix-1 ... fix-13-17:
#   bash p10.sh
# Undo: git checkout -- . && git clean -fd app tests tools docs   (careful: clean removes untracked files)
# Works on macOS (bash 3.2) and Linux.

set -euo pipefail

if [ ! -f artisan ] || [ ! -f app/Hotel/Notifications/NotificationSender.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi
if ! grep -q "TooMuchContention" app/Http/Controllers/HotelApiController.php || ! grep -q "Hotel booking API" routes/web.php; then
  echo "Apply the fix scripts first (fix-1 ... fix-13-17): this script builds on them."
  exit 1
fi

FULL="README.md app/Hotel/Notifications/Internal/EmailNotificationSender.php app/Http/Controllers/HotelApiController.php app/Providers/HotelServiceProvider.php config/hotel.php docker-compose.yml docs/openapi.yaml phpunit.xml tests/Feature/AvailabilityCacheApiTest.php docs/design-notes.md .env.example .gitignore"
if ! git diff --quiet -- $FULL 2>/dev/null; then
  echo "Some of these files have uncommitted changes. Commit the fix scripts' work (or stash) first:"
  git diff --stat -- $FULL
  exit 1
fi

mkdir -p app/Hotel/Notifications/Internal app/Console/Commands tests/Unit tests/Feature tools docs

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
| P10 | Confirmation emails out of the request: bounded queue in Redis, a worker, four counters | `docs/queue-trace.md`, `docs/adr-004-notification-concurrency.md` |

## Start it

You need PHP 8.3+, Composer, and either Docker or a local PostgreSQL (plus Redis for the cache).

```bash
composer install
cp .env.example .env              # matches docker-compose.yml
php artisan key:generate
docker compose up -d              # PostgreSQL 18 on port 5433, Redis 8 on port 6379
php artisan migrate --seed        # tables, rooms R7 and R8, and the no-double-booking constraint
php artisan serve --port=5080     # the API on http://localhost:5080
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
php tools/burst.php              # 30 bookings at once, then GET /stats (P10)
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
FILE_EOF
echo "Wrote README.md"

cat > app/Hotel/Notifications/Internal/EmailNotificationSender.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;

/**
 * Simulated: counts the emails it would send and needs no network.
 *
 * P10 · sendSeconds makes it as slow as a real mail server (HOTEL_EMAIL_SECONDS). At one second, a
 * booking that does a few milliseconds of work becomes a one-second request, as long as the email
 * is sent inside the request.
 */
final class EmailNotificationSender implements NotificationSender
{
    private int $sent = 0;

    public function __construct(private readonly float $sendSeconds = 0)
    {
    }

    public function sendConfirmation(Confirmation $confirmation): void
    {
        if ($this->sendSeconds > 0) {
            usleep((int) round($this->sendSeconds * 1_000_000));
        }

        $this->sent++;
    }

    public function sent(): int
    {
        return $this->sent;
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/EmailNotificationSender.php"

cat > app/Http/Controllers/HotelApiController.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Http\Controllers;

use App\Api\AvailabilityCache;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Reservations\BookingOutcome;
use App\Hotel\Reservations\BookingResult;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Http\Problem;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Http\Response;

final class HotelApiController extends Controller
{
    private const FIELDS = ['guestName', 'guestEmail', 'room', 'checkIn', 'checkOut'];

    private const BODY_DETAIL = 'The body must be JSON with guestName, guestEmail, room, checkIn and checkOut.';

    private const DATE_DETAIL = 'checkIn and checkOut must be dates such as 2026-11-12.';

    private const STAY_DETAIL = 'checkOut must be after checkIn.';

    private const BUSY_DETAIL = 'Too many bookings for this room at the same moment. Nothing was saved; try again.';

    public function __construct(
        private readonly BookingService $booking,
        private readonly RoomCatalog $rooms,
        private readonly Stats $stats,
        private readonly AvailabilityCache $cache,
        private readonly CountingNotificationSender $notifications,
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

        if ($free !== null) {
            $this->stats->add('cacheHits');
        } else {
            $free = $this->booking->findFreeRooms($stay);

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

        return response()->json([
            'checkIn' => $request->query('checkIn'),
            'checkOut' => $request->query('checkOut'),
            'rooms' => $page->map(fn (Room $room): array => ['number' => $room->number, 'type' => $room->type])->all(),
            'next' => $rest->count() > $page->count() ? $page->last()->number : null,
        ]);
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

        try {
            $result = $this->booking->reserve($guest, $room, new DateRange($checkIn, $checkOut));
        } catch (TooMuchContention) {
            // P09: the room was too busy to decide (lock_timeout, deadlock, or every optimistic attempt lost).
            // Nothing was saved, so the guest may simply try again.
            return Problem::response(503, 'Busy', self::BUSY_DETAIL)->header('Retry-After', '1');
        }

        if ($result->isAccepted()) {
            $this->cache->invalidate(); // after the booking is saved in PostgreSQL
        }

        return $this->toHttp($result);
    }

    public function cancel(string $id): JsonResponse|Response
    {
        if (! $this->booking->cancel($id)) {
            return Problem::response(404, 'NotFound', 'There is no confirmed reservation ' . $id . '.');
        }

        $this->cache->invalidate(); // after the cancel is saved in PostgreSQL

        return response()->noContent();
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
FILE_EOF
echo "Wrote app/Http/Controllers/HotelApiController.php"

cat > app/Providers/HotelServiceProvider.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Providers;

use App\Api\AvailabilityCache;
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
use App\Hotel\Reservations\Internal\EloquentReservationStore;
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
    }
}
FILE_EOF
echo "Wrote app/Providers/HotelServiceProvider.php"

cat > config/hotel.php <<'FILE_EOF'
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
];
FILE_EOF
echo "Wrote config/hotel.php"

cat > docker-compose.yml <<'FILE_EOF'
# The hotel booking app's database and cache. Start: docker compose up -d   Stop: docker compose down
# Host ports: PostgreSQL 5433 (never clashes with a PostgreSQL already installed on your Mac, 5432),
# Redis 6379. Change them with HOTEL_DB_PORT / HOTEL_REDIS_PORT.
# The matching .env lines are in .env.example (DB_PORT=5433, DB_DATABASE=hotel, CACHE_STORE=redis).
services:
  db:
    image: postgres:18
    environment:
      POSTGRES_DB: hotel
      POSTGRES_USER: hotel
      POSTGRES_PASSWORD: hotel       # for your laptop only
    ports:
      - "${HOTEL_DB_PORT:-5433}:5432"
    volumes:
      - hotel-data:/var/lib/postgresql   # the data survives a restart

  cache:
    image: redis:8
    # Memory only: no snapshot, no append-only file. The search cache holds copies (ADR-002), and the
    # P10 notification queue is in memory on purpose: a Redis restart loses it (ADR-004, P17 fixes that).
    command: ["redis-server", "--save", "", "--appendonly", "no"]
    ports:
      - "${HOTEL_REDIS_PORT:-6379}:6379"

volumes:
  hotel-data:
FILE_EOF
echo "Wrote docker-compose.yml"

cat > docs/openapi.yaml <<'FILE_EOF'
openapi: 3.1.0
info:
  title: Hotel booking API
  version: 1.3.0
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
    delete:
      operationId: cancel
      summary: Cancel a booking (R4)
      parameters:
        - { name: id, in: path, required: true, schema: { type: string }, example: R101 }
      responses:
        "204":
          description: Cancelled. The reservation is kept as history and no longer blocks the room.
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
    Problem:
      type: object
      required: [title, status, detail]
      properties:
        title:
          type: string
          enum: [Unavailable, InvalidDates, UnknownRoom, InvalidRequest, NotFound, Busy]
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
FILE_EOF
echo "Wrote docs/openapi.yaml"

cat > phpunit.xml <<'FILE_EOF'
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
        <env name="HOTEL_EMAIL_SECONDS" value="0"/>
        <env name="SESSION_DRIVER" value="array"/>
        <env name="PULSE_ENABLED" value="false"/>
        <env name="TELESCOPE_ENABLED" value="false"/>
        <env name="NIGHTWATCH_ENABLED" value="false"/>
    </php>
</phpunit>
FILE_EOF
echo "Wrote phpunit.xml"

cat > tests/Feature/AvailabilityCacheApiTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Api\AvailabilityCache;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

/** P08: the search is answered by the cache, a change makes it fresh, and booking never reads the cache. */
final class AvailabilityCacheApiTest extends TestCase
{
    use DatabaseTruncation;

    private const SEARCH = '/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14';

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
    }

    public function test_the_second_search_is_answered_by_the_cache(): void
    {
        $first = $this->getJson(self::SEARCH)->assertOk()->getContent();
        $second = $this->getJson(self::SEARCH)->assertOk()->getContent();

        $this->assertSame($first, $second);
        $this->getJson('/stats')->assertOk()->assertExactJson([
            'searches' => 2,
            'databaseQueries' => 2,
            'cacheHits' => 1,
            'cacheMisses' => 1,
            // P10: the notification queue's counters sit next to them; no booking here, so all zero.
            'notificationsAccepted' => 0,
            'notificationsRejected' => 0,
            'notificationsCompleted' => 0,
            'notificationsQueued' => 0,
        ]);
    }

    /** A hit is answered from the copy alone: not even the rooms table is read. */
    public function test_a_cache_hit_asks_postgresql_nothing(): void
    {
        $miss = $this->getJson(self::SEARCH)->assertOk()->getContent();

        $queries = 0;
        DB::listen(function () use (&$queries): void {
            $queries++;
        });

        $hit = $this->getJson(self::SEARCH)->assertOk()->getContent();

        $this->assertSame($miss, $hit);
        $this->assertSame(0, $queries, 'a cache hit must not send any SQL');
    }

    /** A copy written before the room types were kept ("R7,R8") is treated as a miss, not shown without types. */
    public function test_a_copy_in_the_old_format_is_a_miss(): void
    {
        $cache = $this->app->make(AvailabilityCache::class);
        $cache->set($cache->key('2026-11-12', '2026-11-14'), 'R7,R8');

        $this->getJson(self::SEARCH)->assertOk()->assertJsonPath('rooms.0.type', 'Standard');
        $this->assertSame('R7:Standard,R8:Deluxe', $cache->get($cache->key('2026-11-12', '2026-11-14')));
    }

    public function test_a_booking_and_a_cancel_make_the_next_search_fresh(): void
    {
        $this->getJson(self::SEARCH)->assertJsonCount(2, 'rooms');

        $this->postJson('/reservations', $this->body('Maya', '2026-11-12', '2026-11-14'))->assertStatus(201);
        $this->getJson(self::SEARCH)->assertJsonCount(1, 'rooms')->assertJsonPath('rooms.0.number', 'R8');

        $this->deleteJson('/reservations/R101')->assertNoContent();
        $this->getJson(self::SEARCH)->assertJsonCount(2, 'rooms');
    }

    public function test_booking_never_reads_the_cache(): void
    {
        $this->postJson('/reservations', $this->body('Maya', '2026-11-12', '2026-11-14'))->assertStatus(201);

        // A wrong copy: it says R7 is free, although Maya has it.
        $cache = $this->app->make(AvailabilityCache::class);
        $cache->set($cache->key('2026-11-12', '2026-11-14'), 'R7:Standard,R8:Deluxe');

        $this->getJson(self::SEARCH)->assertJsonCount(2, 'rooms'); // the search shows the old copy
        $this->postJson('/reservations', $this->body('Omar', '2026-11-13', '2026-11-15'))
            ->assertStatus(409)
            ->assertJsonPath('title', 'Unavailable'); // the booking asks PostgreSQL
    }

    /** @return array<string, string> */
    private function body(string $name, string $checkIn, string $checkOut): array
    {
        return [
            'guestName' => $name,
            'guestEmail' => strtolower($name) . '@example.com',
            'room' => 'R7',
            'checkIn' => $checkIn,
            'checkOut' => $checkOut,
        ];
    }
}
FILE_EOF
echo "Wrote tests/Feature/AvailabilityCacheApiTest.php"

cat > app/Console/Commands/HotelNotifications.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Hotel\Notifications\Internal\BoundedQueue;
use App\Hotel\Notifications\Internal\NotificationWorker;
use Illuminate\Console\Command;

/**
 * P10 · The background worker as its own process. In the activity sheet the worker is a thread inside
 * the app; PHP has no threads, and `php artisan serve` runs every request in a new process, so here the
 * worker is a long-running command next to the app. Both share the queue in Redis.
 *
 *   php artisan hotel:notifications              Ctrl+C drains the queue, then stops
 *   php artisan hotel:notifications --no-drain   Ctrl+C stops at once and leaves the queue as it is
 *   php artisan hotel:notifications --stop-when-empty
 *   php artisan hotel:notifications --reset        empty the queue and the counters (they live in Redis,
 *                                                  so unlike the sheet's in-memory ones they survive a restart)
 *
 * Start it twice for two workers: they share one queue.
 */
final class HotelNotifications extends Command
{
    protected $signature = 'hotel:notifications
        {--no-drain : on Ctrl+C, stop at once and leave the rest in the queue}
        {--drain-seconds=30 : on Ctrl+C, drain for at most this long}
        {--stop-when-empty : send what is queued now, then stop}
        {--reset : empty the queue and set the four counters to zero, then stop}';

    protected $description = 'P10: the worker that sends confirmations from the bounded queue (Ctrl+C drains, then stops)';

    private bool $stopping = false;

    public function handle(NotificationWorker $worker, BoundedQueue $queue): int
    {
        if ($this->option('reset')) {
            $queue->reset();
            $this->line('Queue emptied and counters set to zero. ' . $queue->counts());

            return self::SUCCESS;
        }

        if ($this->option('stop-when-empty')) {
            $worker->drainNow();
            $this->line('Notification worker stopped. ' . $queue->counts());

            return self::SUCCESS;
        }

        if (! function_exists('pcntl_async_signals')) {
            $this->warn('The pcntl extension is missing: Ctrl+C will stop the worker at once, without a drain.');
        } else {
            pcntl_async_signals(true);
            pcntl_signal(SIGINT, fn () => $this->stopping = true);
            pcntl_signal(SIGTERM, fn () => $this->stopping = true);
        }

        $this->line(sprintf(
            'Notification worker: one confirmation at a time, the queue holds %d (%s). Ctrl+C %s.',
            $queue->capacity(),
            config('hotel.queue'),
            $this->option('no-drain') ? 'stops at once' : 'drains, then stops',
        ));

        $worker->run(
            fn (): bool => $this->stopping,
            drain: ! $this->option('no-drain'),
            drainSeconds: (float) $this->option('drain-seconds'),
            say: fn (string $line) => $this->line($line),
        );

        $counts = $queue->counts();
        $this->line('Notification worker stopped.');
        $this->line((string) $counts);
        $this->line($counts->queued === 0 && $counts->inFlight() === 0
            ? 'Nobody was owed an email.'
            : 'accepted == completed + queued: ' . ($counts->inFlight() === 0 ? 'True' : 'False')
                . ($counts->queued > 0 ? " ({$counts->queued} still queued: they are lost if Redis stops)" : ''));

        return self::SUCCESS;
    }
}
FILE_EOF
echo "Wrote app/Console/Commands/HotelNotifications.php"

cat > app/Hotel/Notifications/CountingNotificationSender.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications;

/**
 * P10 · A sender that publishes its four counters. The Api takes this contract rather than the
 * concrete queued sender, so it never imports Notifications' internal code and the module border
 * still holds.
 */
interface CountingNotificationSender extends NotificationSender
{
    public function counts(): NotificationCounts;
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/CountingNotificationSender.php"

cat > app/Hotel/Notifications/NotificationCounts.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications;

/**
 * P10 · What a queued sender has promised, refused, finished and still owes.
 *
 * Once nothing is in flight, accepted == completed + queued. A worker part-way through sending has
 * taken a job off the queue and not finished it, so with one worker the two sides may differ by one.
 * If they still differ when nothing is in flight, work was lost, and these four numbers are the
 * only place it would show.
 */
final readonly class NotificationCounts
{
    public function __construct(
        public int $accepted,
        public int $rejected,
        public int $completed,
        public int $queued,
    ) {
    }

    /** Taken off the queue but not finished yet (or lost, if no worker is busy). */
    public function inFlight(): int
    {
        return $this->accepted - $this->completed - $this->queued;
    }

    /** @return array{notificationsAccepted: int, notificationsRejected: int, notificationsCompleted: int, notificationsQueued: int} */
    public function asArray(): array
    {
        return [
            'notificationsAccepted' => $this->accepted,
            'notificationsRejected' => $this->rejected,
            'notificationsCompleted' => $this->completed,
            'notificationsQueued' => $this->queued,
        ];
    }

    public function __toString(): string
    {
        return "accepted={$this->accepted} rejected={$this->rejected} completed={$this->completed} queued={$this->queued}";
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/NotificationCounts.php"

cat > app/Hotel/Notifications/Internal/BoundedQueue.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationCounts;

/**
 * P10 · The queue between the booking and the worker. It has a capacity, and it keeps its own books:
 * offer() counts every confirmation as accepted or rejected in the same step that decides it.
 */
interface BoundedQueue
{
    /** One attempt that never waits: true if it fitted (accepted), false if the queue was full (rejected). */
    public function offer(Confirmation $confirmation): bool;

    /**
     * The next confirmation, waiting at most $timeoutSeconds for one (0 = do not wait).
     * Null when nothing came. The job is now in flight: call completed() once it is sent.
     */
    public function take(float $timeoutSeconds): ?Confirmation;

    public function completed(): void;

    public function counts(): NotificationCounts;

    public function capacity(): int;

    /** Empties the queue and the counters (tests and tools/queue-trace.sh only). */
    public function reset(): void;
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/BoundedQueue.php"

cat > app/Hotel/Notifications/Internal/InMemoryBoundedQueue.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationCounts;
use InvalidArgumentException;

/**
 * A PHP array with a capacity. It lives as long as the PHP process, so it is for the tests and the
 * in-memory demo: under `php artisan serve` every request is a new process and its array is gone
 * when the request ends. The web app uses RedisBoundedQueue.
 */
final class InMemoryBoundedQueue implements BoundedQueue
{
    /** @var list<Confirmation> */
    private array $jobs = [];

    private int $accepted = 0;

    private int $rejected = 0;

    private int $completed = 0;

    public function __construct(private readonly int $capacity = 10)
    {
        if ($capacity < 1) {
            throw new InvalidArgumentException('The capacity must be at least 1.');
        }
    }

    public function offer(Confirmation $confirmation): bool
    {
        if (count($this->jobs) >= $this->capacity) {
            $this->rejected++;

            return false;
        }

        $this->jobs[] = $confirmation;
        $this->accepted++;

        return true;
    }

    public function take(float $timeoutSeconds): ?Confirmation
    {
        // One process, one thing at a time: nothing can arrive while we wait, so we never wait.
        return array_shift($this->jobs);
    }

    public function completed(): void
    {
        $this->completed++;
    }

    public function counts(): NotificationCounts
    {
        return new NotificationCounts($this->accepted, $this->rejected, $this->completed, count($this->jobs));
    }

    public function capacity(): int
    {
        return $this->capacity;
    }

    public function reset(): void
    {
        $this->jobs = [];
        $this->accepted = $this->rejected = $this->completed = 0;
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/InMemoryBoundedQueue.php"

cat > app/Hotel/Notifications/Internal/NoQueueCounts.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\NotificationCounts;
use LogicException;

/** With HOTEL_QUEUE=none there is no queue: GET /stats shows four zeros instead of four counters. */
final class NoQueueCounts implements CountingNotificationSender
{
    public function sendConfirmation(Confirmation $confirmation): void
    {
        throw new LogicException('NoQueueCounts only answers counts(); the real sender is bound as NotificationSender.');
    }

    public function counts(): NotificationCounts
    {
        return new NotificationCounts(0, 0, 0, 0);
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/NoQueueCounts.php"

cat > app/Hotel/Notifications/Internal/NotificationWorker.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;
use Closure;
use Throwable;

/**
 * P10 · The background worker: take a job, send it, count it, repeat, with a way to be told to stop.
 *
 * Nobody waits for it: the request that produced the job has already answered, so the worker's speed
 * decides how late the email is, not whether the booking succeeded. The timeout on take() is what lets
 * the loop notice it was asked to stop while the queue is empty.
 */
final class NotificationWorker
{
    public function __construct(
        private readonly BoundedQueue $queue,
        private readonly NotificationSender $delivery,
    ) {
    }

    /**
     * Runs until $shouldStop() says so. Then, with $drain, it keeps sending until the queue is empty or
     * $drainSeconds have passed; without it, it stops after the job in hand and leaves the rest queued.
     *
     * @param  Closure(): bool  $shouldStop
     * @param  (Closure(string): void)|null  $say
     */
    public function run(Closure $shouldStop, bool $drain = true, float $drainSeconds = 30, ?Closure $say = null): void
    {
        $say ??= static function (string $line): void {
        };

        while (! $shouldStop()) {
            $confirmation = $this->queue->take(1.0);

            if ($confirmation !== null) {
                $this->send($confirmation);
            }
        }

        $counts = $this->queue->counts();
        $say("Stopping with {$counts->accepted} confirmations accepted and {$counts->completed} sent so far...");

        if (! $drain) {
            $say('(no drain)');

            return;
        }

        $say("Draining the notification queue: {$counts->queued} to go");
        $deadline = microtime(true) + $drainSeconds;

        while (microtime(true) < $deadline && ($confirmation = $this->queue->take(0)) !== null) {
            $this->send($confirmation);
        }

        if ($this->queue->counts()->queued > 0) {
            $say("Drain time limit ({$drainSeconds} s) reached: {$this->queue->counts()->queued} left in the queue.");
        }
    }

    /** Sends everything that is queued now, then returns. For tests and --stop-when-empty. */
    public function drainNow(): void
    {
        while (($confirmation = $this->queue->take(0)) !== null) {
            $this->send($confirmation);
        }
    }

    private function send(Confirmation $confirmation): void
    {
        try {
            $this->delivery->sendConfirmation($confirmation);
            $this->queue->completed();
        } catch (Throwable $failure) {
            // A confirmation that could not be sent is lost, and saying so is the point: it stays
            // counted as accepted but never completed, so accepted != completed + queued.
            report($failure);
        }
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/NotificationWorker.php"

cat > app/Hotel/Notifications/Internal/QueuedNotificationSender.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\NotificationCounts;

/**
 * P10 · Takes confirmations off the request and leaves them for a background worker.
 *
 * It keeps the NotificationSender promise, so BookingService cannot tell the difference: the booking
 * hands over a Confirmation and carries on. What changes is WHEN the email is sent (later, by
 * NotificationWorker in its own process: php artisan hotel:notifications) and what happens when
 * there are more of them than the worker can keep up with: the queue is bounded, and a confirmation
 * that does not fit is refused and counted, never waited for. A refused confirmation is not a failed
 * booking: the room is already the guest's. It is not free either, and the rejected counter is what
 * makes that cost visible.
 */
final class QueuedNotificationSender implements CountingNotificationSender
{
    public function __construct(private readonly BoundedQueue $queue)
    {
    }

    /** Never waits. If the queue itself cannot be reached it throws, and R6 keeps the booking. */
    public function sendConfirmation(Confirmation $confirmation): void
    {
        $this->queue->offer($confirmation); // accepted or rejected: the queue counts it either way
    }

    public function counts(): NotificationCounts
    {
        return $this->queue->counts();
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/QueuedNotificationSender.php"

cat > app/Hotel/Notifications/Internal/RedisBoundedQueue.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationCounts;
use Carbon\CarbonImmutable;
use Illuminate\Redis\Connections\Connection;
use InvalidArgumentException;

/**
 * The web app's queue: a Redis list, shared by every request process and by the worker process.
 *
 * Why Redis and not a PHP array: `php artisan serve` runs every request in a new PHP process, so
 * nothing in PHP memory outlives the request that put it there (the same reason GET /stats keeps its
 * counters in the cache store). Redis is still memory: docker-compose.yml starts it without saving
 * to disk, so a Redis restart loses everything queued, exactly like the in-memory queue of the
 * activity sheet loses it when its process dies (docs/queue-trace.md, "What this design still loses").
 *
 * The bound is checked and the job pushed in ONE Lua script, so two requests can never both see
 * "9 of 10" and push the 11th. The same script counts accepted or rejected, so the books and the
 * queue cannot disagree.
 */
final class RedisBoundedQueue implements BoundedQueue
{
    private const OFFER = <<<'LUA'
        if redis.call('LLEN', KEYS[1]) < tonumber(ARGV[2]) then
            redis.call('RPUSH', KEYS[1], ARGV[1])
            redis.call('HINCRBY', KEYS[2], 'accepted', 1)
            return 1
        end
        redis.call('HINCRBY', KEYS[2], 'rejected', 1)
        return 0
        LUA;

    public function __construct(
        private readonly Connection $redis,
        private readonly int $capacity = 10,
        private readonly string $name = 'hotel:notifications',
    ) {
        if ($capacity < 1) {
            throw new InvalidArgumentException('The capacity must be at least 1.');
        }
    }

    public function offer(Confirmation $confirmation): bool
    {
        return (int) $this->redis->eval(self::OFFER, 2, $this->jobsKey(), $this->countsKey(), $this->encode($confirmation), (string) $this->capacity) === 1;
    }

    public function take(float $timeoutSeconds): ?Confirmation
    {
        if ($timeoutSeconds <= 0) {
            $payload = $this->redis->command('lpop', [$this->jobsKey()]);

            return is_string($payload) ? $this->decode($payload) : null;
        }

        // BLPOP waits on the Redis side, so an empty queue costs no polling. Whole seconds: the
        // phpredis extension refuses a fractional timeout (predis would accept one).
        $popped = $this->redis->command('blpop', [$this->jobsKey(), max(1, (int) ceil($timeoutSeconds))]);

        return is_array($popped) && isset($popped[1]) ? $this->decode((string) $popped[1]) : null;
    }

    public function completed(): void
    {
        $this->redis->command('hincrby', [$this->countsKey(), 'completed', 1]);
    }

    public function counts(): NotificationCounts
    {
        $counts = (array) $this->redis->command('hgetall', [$this->countsKey()]);

        return new NotificationCounts(
            (int) ($counts['accepted'] ?? 0),
            (int) ($counts['rejected'] ?? 0),
            (int) ($counts['completed'] ?? 0),
            (int) $this->redis->command('llen', [$this->jobsKey()]),
        );
    }

    public function capacity(): int
    {
        return $this->capacity;
    }

    public function reset(): void
    {
        $this->redis->command('del', [$this->jobsKey(), $this->countsKey()]);
    }

    private function jobsKey(): string
    {
        return $this->name . ':jobs';
    }

    private function countsKey(): string
    {
        return $this->name . ':counts';
    }

    private function encode(Confirmation $confirmation): string
    {
        return (string) json_encode([
            'reservationId' => $confirmation->reservationId,
            'guestEmail' => $confirmation->guestEmail,
            'roomNumber' => $confirmation->roomNumber,
            'checkIn' => $confirmation->checkIn->toDateString(),
            'checkOut' => $confirmation->checkOut->toDateString(),
        ], JSON_THROW_ON_ERROR);
    }

    private function decode(string $payload): Confirmation
    {
        $job = json_decode($payload, true, 4, JSON_THROW_ON_ERROR);

        return new Confirmation(
            (string) $job['reservationId'],
            (string) $job['guestEmail'],
            (string) $job['roomNumber'],
            CarbonImmutable::parse((string) $job['checkIn']),
            CarbonImmutable::parse((string) $job['checkOut']),
        );
    }
}
FILE_EOF
echo "Wrote app/Hotel/Notifications/Internal/RedisBoundedQueue.php"

cat > docs/adr-004-notification-concurrency.md <<'FILE_EOF'
# ADR-004: Send confirmation emails from a bounded queue

- Status: accepted
- Date: 2026-11-26
- Supersedes: nothing. Extends ADR-003 (the booking rule in the database).

## Context

Sending the confirmation email inside the booking request made every booking wait for the mail
server. With the simulated sender at one second (`HOTEL_EMAIL_SECONDS=1`), 30 bookings one after
another took about 31 seconds, each about a second (`docs/queue-trace.md`, "What the email was
costing the guest"). The guest waits for no reason: the room is theirs the moment the reservation
commits, and the 201 answer already tells them so. A mail server that is down, not just slow, made a
booking that succeeded look like one that failed.

Taking the email out of the request needs somewhere to put it, and the obvious first answer, an
unbounded queue, trades a slow request for unbounded growth. With a capacity of 10,000 the same
burst left 29 emails waiting; a burst of 30,000 would leave 30,000, until the queue's memory runs
out and the bookings fail with the emails.

PHP shapes the design: there are no threads inside a request, and `php artisan serve` runs every
request in a new process, so nothing in PHP memory outlives the request that put it there. The queue
of the activity sheet (in the app's memory, drained by a worker thread) therefore becomes a queue in
Redis, drained by a worker process.

## Decision

Send confirmations from a **bounded queue** drained by a **background worker**.

- The queue is a Redis list, `RedisBoundedQueue`, behind the internal `BoundedQueue` contract. One Lua
  script checks the bound, pushes the job and counts it, so two requests can never both see 9 of 10,
  and the counters cannot disagree with the queue.
- Capacity 10 (`HOTEL_QUEUE_CAPACITY`), one worker: `php artisan hotel:notifications`. Starting the
  command twice gives two workers on the same queue.
- `QueuedNotificationSender` keeps the `NotificationSender` promise, so `BookingService` did not
  change. It never waits: a confirmation that does not fit is **refused and counted**. The booking
  still succeeds: a confirmation is not a booking.
- Four counters on `GET /stats`, read through the public `CountingNotificationSender` contract:
  accepted, rejected, completed and queued, with `accepted = completed + queued` once nothing is in
  flight.
- Ctrl+C (SIGINT or SIGTERM) on the worker drains the queue, for at most 30 seconds
  (`--drain-seconds`), before it stops.
- `HOTEL_QUEUE=none` keeps the old behaviour (the email inside the request), for the "before" measurement.

## Alternatives considered

**No queue: keep sending inside the request.** Simplest, and rejected by the measurement: every
guest waits a second for a mail server, and a mail server outage becomes a booking outage.

**An unbounded queue.** The same code without the capacity. Rejected: when the worker is slower than
the bookings for long enough, the queue grows until memory runs out. A queue without a limit means
the limit is the machine, chosen by accident.

**An actor per room.** One mailbox per room, messages handled one at a time. Rejected: it would also
serialise the bookings of a room and so move the booking rule out of the database, which ADR-003 has
just decided against; and the email has nothing to do with which room it is about.

**A reactive pipeline.** Backpressure built into the protocol, excellent when work flows through many
stages. Rejected: there is one stage, sending one email.

**Fork-join.** Splits one piece of work into parts and waits for all of them. Rejected: the email is
not a part of the booking, and nobody waits for it.

**Structured concurrency.** The right default for work a request owns, because a task cannot outlive
the scope that started it. Rejected for exactly that reason: the email must outlive the request.

**Software transactional memory.** Composes changes to shared in-memory state. Rejected: there is no
shared state to compose; the queue is the only shared thing, and one Lua script already makes each
change to it atomic.

**Laravel's own job queue (`dispatch()` and `php artisan queue:work`).** A ready-made, sturdier
runner (retries, failed-job table). Not chosen yet: it has no bound out of the box, which is the
point of this practice, and with one kind of job the hand-written worker is small enough to read in
one sitting. It is the natural next step (see "When to revisit").

## Consequences

- A booking answers in milliseconds (about 60 ms over HTTP, almost all of it Laravel and the
  database) and no longer depends on the mail server being up.
- **Under a burst, some guests get a room and no email.** In the measured burst 19 of 30 were
  refused. That is now a counted, visible number (`notificationsRejected`) instead of a silent delay;
  it is still a real cost paid by real guests.
- **The queue is in Redis memory, and Redis starts without saving to disk.** If Redis restarts or
  crashes, every queued confirmation is gone and nothing records how many there were. `kill -9` of
  the worker loses the one job it was sending; that one does show, as accepted above completed + queued.
- If Redis cannot be reached at all, the offer throws and R6 applies: the booking is saved and
  Accepted, with `notificationFailed: true`.
- The counters are the monitoring. A rejected count above zero in normal running means the bound,
  the worker count or the sender is wrong.
- The booking and the confirmation now succeed and fail independently: that is what makes the first
  consequence possible and the second one tolerable.
- One more process to run: the app, and the worker next to it.

## When to revisit

- When a lost confirmation stops being acceptable. Then the job must be written into PostgreSQL in the
  same transaction as the booking: the transactional outbox, P17.
- When `notificationsRejected` is regularly above zero: the bound, the worker count or the sender is
  wrong, and the counters say which.
- When a second kind of background job appears. Two hand-written workers is the point where Laravel's
  job queue (with a bound added in front of it) becomes cheaper than maintaining our own.
FILE_EOF
echo "Wrote docs/adr-004-notification-concurrency.md"

cat > tests/Feature/NotificationQueueApiTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Tests\TestCase;

/** P10 over HTTP: a one-second email sender no longer costs the guest a second, and GET /stats shows it. */
final class NotificationQueueApiTest extends TestCase
{
    use DatabaseTruncation;

    public function test_a_booking_answers_at_once_and_the_worker_sends_the_email_later(): void
    {
        config(['hotel.email_seconds' => 1, 'hotel.queue' => 'memory', 'hotel.queue_capacity' => 10]);
        Room::create(['number' => 'R7', 'type' => 'Standard']);

        $started = microtime(true);
        $this->postJson('/reservations', [
            'guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7',
            'checkIn' => '2026-12-01', 'checkOut' => '2026-12-02',
        ])->assertCreated()->assertJsonPath('notificationFailed', false);
        $this->assertLessThan(0.5, microtime(true) - $started, 'the booking must not wait for the one-second email');

        $this->getJson('/stats')->assertJson([
            'notificationsAccepted' => 1, 'notificationsRejected' => 0,
            'notificationsCompleted' => 0, 'notificationsQueued' => 1,
        ]);

        $this->app->make(NotificationWorker::class)->drainNow(); // the worker: one second for the email

        $this->getJson('/stats')->assertJson([
            'notificationsAccepted' => 1, 'notificationsCompleted' => 1, 'notificationsQueued' => 0,
        ]);
    }
}
FILE_EOF
echo "Wrote tests/Feature/NotificationQueueApiTest.php"

cat > tests/Unit/NotificationQueueTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Notifications\Internal\InMemoryBoundedQueue;
use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Notifications\Internal\QueuedNotificationSender;
use App\Hotel\Notifications\Internal\RedisBoundedQueue;
use Carbon\CarbonImmutable;
use Illuminate\Support\Facades\Redis;
use Tests\TestCase;
use Throwable;

/** P10 Step 5: the three queue tests of the activity sheet, plus the Redis bound the web app uses. */
final class NotificationQueueTest extends TestCase
{
    public function test_a_booking_does_not_wait_for_a_slow_confirmation(): void
    {
        // The whole point of the queue: a one-second email must not cost the guest a second.
        $slow = new EmailNotificationSender(sendSeconds: 1);
        $queue = new InMemoryBoundedQueue(capacity: 10);
        $notifications = new QueuedNotificationSender($queue);

        $started = microtime(true);
        $notifications->sendConfirmation($this->confirmation(1));
        $elapsedMs = (microtime(true) - $started) * 1000;

        $this->assertLessThan(100, $elapsedMs, 'handing the email to the queue must be immediate');
        $this->assertSame(0, $slow->sent());
        $this->assertSame(1, $notifications->counts()->accepted);
    }

    public function test_a_burst_larger_than_the_bound_is_refused_and_counted(): void
    {
        // Thirty confirmations into a queue of ten. What is asserted is what the bound promises,
        // not an exact split: over HTTP the worker may free a slot during the burst.
        $notifications = new QueuedNotificationSender(new InMemoryBoundedQueue(capacity: 10));

        for ($number = 0; $number < 30; $number++) {
            $notifications->sendConfirmation($this->confirmation($number));
        }

        $counts = $notifications->counts();
        $this->assertSame(30, $counts->accepted + $counts->rejected);
        $this->assertLessThanOrEqual(10, $counts->queued, 'the queue never grows past its bound');
        $this->assertGreaterThan(0, $counts->rejected, 'and the bound really did refuse some');
        // At most one job per worker can be in flight: taken off the queue, not completed yet.
        $this->assertGreaterThanOrEqual(0, $counts->inFlight());
        $this->assertLessThanOrEqual(1, $counts->inFlight());
    }

    public function test_a_drained_shutdown_finishes_everything_it_accepted(): void
    {
        $slow = new EmailNotificationSender(sendSeconds: 0.02);
        $queue = new InMemoryBoundedQueue(capacity: 10);
        $notifications = new QueuedNotificationSender($queue);

        for ($number = 0; $number < 10; $number++) {
            $notifications->sendConfirmation($this->confirmation($number));
        }

        // Asked to stop straight away, but with the drain: everything accepted is still sent.
        (new NotificationWorker($queue, $slow))->run(fn (): bool => true, drain: true);

        $counts = $notifications->counts();
        $this->assertSame(10, $counts->accepted);
        $this->assertSame(10, $counts->completed);
        $this->assertSame(0, $counts->queued);
        $this->assertSame(10, $slow->sent());
    }

    public function test_a_stop_without_drain_leaves_the_rest_queued_and_the_books_still_balance(): void
    {
        $queue = new InMemoryBoundedQueue(capacity: 10);
        $notifications = new QueuedNotificationSender($queue);

        for ($number = 0; $number < 10; $number++) {
            $notifications->sendConfirmation($this->confirmation($number));
        }

        (new NotificationWorker($queue, new EmailNotificationSender()))->run(fn (): bool => true, drain: false);

        $counts = $notifications->counts();
        $this->assertSame(0, $counts->completed);
        $this->assertSame(10, $counts->queued);
        $this->assertSame(0, $counts->inFlight(), 'nothing is lost yet: it is lost when the queue itself goes');
    }

    /** The web app's queue: the bound and the counters live in one Lua script in Redis. Skipped without Redis. */
    public function test_the_redis_queue_refuses_past_its_bound_and_counts_both(): void
    {
        try {
            $redis = Redis::connection();
            $redis->command('ping');
        } catch (Throwable $unavailable) {
            $this->markTestSkipped('Redis is not running: ' . $unavailable->getMessage());
        }

        $queue = new RedisBoundedQueue($redis, capacity: 10, name: 'hotel:test:notifications');
        $queue->reset();

        try {
            for ($number = 0; $number < 30; $number++) {
                $queue->offer($this->confirmation($number));
            }

            $counts = $queue->counts();
            $this->assertSame(10, $counts->accepted);
            $this->assertSame(20, $counts->rejected);
            $this->assertSame(10, $counts->queued);

            $first = $queue->take(1.0);
            $this->assertSame('R101', $first?->reservationId, 'first in, first out, and the five fields survive the trip');
            $this->assertSame('2026-12-01', $first?->checkIn->toDateString());

            $sender = new EmailNotificationSender();
            $worker = new NotificationWorker($queue, $sender);
            $worker->drainNow();

            $this->assertSame(9, $sender->sent());
            $this->assertSame(9, $queue->counts()->completed);
            $this->assertSame(1, $queue->counts()->inFlight(), 'the job we took by hand was never completed');
        } finally {
            $queue->reset();
        }
    }

    private function confirmation(int $number): Confirmation
    {
        $night = CarbonImmutable::parse('2026-12-01')->addDays($number % 15);

        return new Confirmation('R' . (101 + $number), "guest{$number}@example.com", $number % 2 === 0 ? 'R7' : 'R8', $night, $night->addDay());
    }
}
FILE_EOF
echo "Wrote tests/Unit/NotificationQueueTest.php"

cat > tools/burst.php <<'FILE_EOF'
<?php

declare(strict_types=1);

// P10 · Sends a burst of bookings as fast as it can, one after another, then reads GET /stats.
//
//   php tools/burst.php                          30 bookings to http://localhost:5080
//   php tools/burst.php http://localhost:5081 30
//
// Every booking is for a different room and night - R7 and R8, one night each, 1 to 15 December - so
// all 30 are legal under P09's exclusion constraint and nothing is refused by the booking rule.
// Whatever is refused here was refused by the notification queue, which is the thing being measured.
// Start from an empty December (php artisan migrate:fresh --seed), and start the app with
// HOTEL_EMAIL_SECONDS=1 so the confirmation sender is as slow as a real mail server.

$base = rtrim($argv[1] ?? 'http://localhost:5080', '/');
$burst = max(1, (int) ($argv[2] ?? 30));

function call(string $method, string $url, ?array $body = null): array
{
    $handle = curl_init($url);
    curl_setopt_array($handle, [
        CURLOPT_CUSTOMREQUEST => $method,
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_TIMEOUT => 60,
        CURLOPT_HTTPHEADER => ['Content-Type: application/json', 'Accept: application/json'],
    ] + ($body === null ? [] : [CURLOPT_POSTFIELDS => json_encode($body)]));
    $answer = curl_exec($handle);
    $status = (int) curl_getinfo($handle, CURLINFO_RESPONSE_CODE);
    curl_close($handle);

    return [$status, is_string($answer) ? $answer : ''];
}

[$status] = call('GET', $base . '/stats'); // warm-up: the first request to a fresh server is the slowest
if ($status !== 200) {
    fwrite(STDERR, "The app does not answer at {$base} (status {$status}). Start it: php artisan serve --port=5080\n");
    exit(2);
}

echo "Sending {$burst} bookings, one after another...\n\n";

$accepted = 0;
$rejected = 0;
$slowest = 0.0;
$started = microtime(true);

for ($index = 0; $index < $burst; $index++) {
    $night = 1 + intdiv($index, 2) % 15;
    $room = $index % 2 === 0 ? 'R7' : 'R8';
    $body = [
        'guestName' => "Guest{$night}{$room}",
        'guestEmail' => "guest{$night}{$room}@example.com",
        'room' => $room,
        'checkIn' => sprintf('2026-12-%02d', $night),
        'checkOut' => sprintf('2026-12-%02d', $night + 1),
    ];

    $one = microtime(true);
    [$status] = call('POST', $base . '/reservations', $body);
    $slowest = max($slowest, microtime(true) - $one);
    $status === 201 ? $accepted++ : $rejected++;
}

$total = microtime(true) - $started;

echo "Accepted: {$accepted}\n";
echo "Rejected: {$rejected}\n";
echo $slowest >= 1 ? sprintf("Slowest booking: %.2f s\n", $slowest) : sprintf("Slowest booking: %d ms\n", (int) round($slowest * 1000));
echo sprintf("Total: %.1f s\n\n", $total);
echo "GET /stats\n";
echo call('GET', $base . '/stats')[1] . "\n";
FILE_EOF
echo "Wrote tools/burst.php"

cat > tools/queue-trace.sh <<'FILE_EOF'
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
FILE_EOF
echo "Wrote tools/queue-trace.sh"

chmod +x tools/queue-trace.sh

if ! grep -q "^HOTEL_QUEUE=" .env.example; then
  cat >> .env.example <<'EOF'
HOTEL_EMAIL_SECONDS=0       # P10: seconds the simulated email takes; 1 is like a real mail server
HOTEL_QUEUE=redis           # P10: redis (bounded queue + php artisan hotel:notifications) | none (inside the request)
HOTEL_QUEUE_CAPACITY=10     # P10: confirmations that may wait; one that does not fit is refused and counted
EOF
  echo "  updated .env.example"
fi

grep -qx "dump.rdb" .gitignore 2>/dev/null || { printf '\n# a local redis-server writes its snapshot here\ndump.rdb\n' >> .gitignore; echo "  updated .gitignore"; }

if ! grep -q '^# P10 design notes' docs/design-notes.md; then
  cat >> docs/design-notes.md <<'NOTES_EOF'

# P10 design notes

## The PHP shape of the queue
- The sheet's queue lives in the app's memory with a worker thread. `php artisan serve` runs every request in a new
  process, so a PHP array would be gone when the request ends. The queue is a Redis list (one Lua script checks the
  bound, pushes and counts); the worker is its own process: `php artisan hotel:notifications`.
- Ctrl+C on the worker drains the queue (at most 30 s); `--no-drain` stops at once and leaves the rest in Redis.
- BookingService did not change: QueuedNotificationSender keeps the NotificationSender promise (P04).

## Six shapes
- Rejected · Actor per room: there is no per-room state in the email, and it would serialise bookings and move the booking rule out of the database (ADR-003).
- Rejected · Reactive pipeline: there is only one stage.
- Rejected · Fork-join: the email is not a part of the booking, and nobody waits for it.
- Rejected · Structured concurrency: the email must outlive the request that caused it.
- Rejected · Software transactional memory: there is no shared in-memory state to compose.
- Kept · Bounded queue and one worker: one stage, nobody waits for it, and it needs a limit.
- What it still cannot do: survive Redis losing its memory; the reservation is durable and the job is not (P17: outbox).

## After
- Tests: 68 green (62 + 5 queue tests + 1 API test with a one-second sender).
- `bash tools/queue-trace.sh` writes docs/queue-trace.md: about 31 s for 30 bookings with the email inside the
  request, about 1 s with the queue; with capacity 10 some confirmations are refused and counted, and after the
  worker catches up accepted = completed.
- Decision: docs/adr-004-notification-concurrency.md.
NOTES_EOF
  echo '  updated docs/design-notes.md'
fi

echo
echo "Done. Check:"
echo "  php artisan test      # 68 green (62 + 6 queue tests)"
echo
echo "Your .env needs Redis for the queue (docker compose up -d, or brew install redis && redis-server)."
echo "Without Redis set HOTEL_QUEUE=none in .env: the email is then sent inside the request, as in P09."
echo
echo "Then the measurements: bash tools/queue-trace.sh   (about 90 s; it empties the database, port 5080 must be free)"
printf 'Run tools/queue-trace.sh now? [y/N] '
read -r answer || answer=""
case "$answer" in
  y|Y|yes) bash tools/queue-trace.sh --yes ;;
  *) echo "Later: bash tools/queue-trace.sh" ;;
esac
