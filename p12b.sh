#!/usr/bin/env bash
# P12b · Both or neither across two databases: two-phase commit and its blocking window.
#
# What it adds to the Laravel project (activity sheet P12b, Steps 1-6, mapped onto Laravel without Docker):
#   - Step 1  bin/payments.sh: max_prepared_transactions = 10 (one restart of PostgreSQL), the payments database
#             hotel_payments (+ hotel_payments_test) from db/payments.sql, the decisions table (a migration);
#             the sheet's payments service in docker-compose.yml (port 5435)
#   - Step 2  docs/two-databases.md: R901 one after the other, R902 with promises - the psql for Laravel's tables
#   - Step 3  a deposit of 120 EUR a night (402 DepositDeclined, 503 NotBooked), App\Api\Commit\TwoPhaseCommit,
#             the unit of work in HotelApiController; openapi.yaml 1.6.0
#   - Step 4  php tools/commit_cost.php -> docs/two-phase-cost.md
#   - Step 5  HOTEL_CRASH_BETWEEN_PHASES=1, finishing a stuck promise from the decisions table
#   - Step 6  docs/adr-007-two-phase-commit.md, the P12b design notes, README
#   Tests: 84 -> 93.
#
# Usage, from the project folder (the one that contains 'artisan'), after p12.sh:
#   bash p12b.sh
#   bash bin/payments.sh setup
#   php artisan migrate
#   php artisan test
# Works on macOS (bash 3.2) and Linux.
set -euo pipefail
if [ ! -f artisan ] || [ ! -f app/Http/Controllers/HotelApiController.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi
if ! grep -q "ReadYourWrites" app/Http/Controllers/HotelApiController.php; then
  echo "Apply p12.sh first: this script builds on it."
  exit 1
fi
if grep -q "TwoPhaseCommit" app/Http/Controllers/HotelApiController.php; then
  echo "P12b is already applied (HotelApiController uses TwoPhaseCommit). Nothing was changed."
  exit 0
fi
# Each file this script replaces must be exactly as p12.sh left it, so none of your own changes is lost.
changed_by_you=""
check() { [ "$(git hash-object "$1" 2>/dev/null)" = "$2" ] || changed_by_you="$changed_by_you $1"; }
check .env.example c7eaf603ab4818ee386ba619bb9f64023830a74c
check README.md 5637ef300e5311e672913fbc0739bd1664d882f3
check app/Api/CountingReservationStore.php 01c22ea20224efe8d2db394853f0b52194a7cd00
check app/Hotel/Payments/Internal/SimulatedPaymentService.php 6a413a696297f673aeff80ab83958a58148a7064
check app/Hotel/Payments/PaymentService.php 29006b00ed80202fc4718e50303860a07be32d22
check app/Hotel/Payments/PaymentStatus.php 62afa0271ebb5dd5b82c5ee34239ef2ea0a20318
check app/Hotel/Reservations/BookingOutcome.php 8a510048fc3d2484459e7d3f1713a5ecedb7985d
check app/Hotel/Reservations/BookingResult.php 0f89e109a7db59858fa87f30146a58e5ab9321b9
check app/Hotel/Reservations/BookingService.php 1daf6c202aea63ffc425d37788d1b600465fbd34
check app/Hotel/Reservations/DateRange.php a0048ade82561261c545c45bc41f9ab80602b4ef
check app/Hotel/Reservations/Internal/EloquentReservationStore.php ea31423902438e88f992dc56bebceaa5495a8ffa
check app/Hotel/Reservations/Internal/InMemoryReservationStore.php 9df7f566a459d0d899e5ba49146fbd1082dc22d2
check app/Hotel/Reservations/ReservationStore.php 03cd39ad75c15c7d4245d4acf8ba2b95f2eed1b3
check app/Http/Controllers/HotelApiController.php 9416335a86f0c7fc659b1be068297421e1ca2911
check app/Providers/HotelServiceProvider.php d7957b3b28d99f47c718266eaa89a1e667995b13
check bin/replica.sh 46338ec015beb6d8e21c1ed47009345cde6c73c3
check config/database.php 10b24c3ccf77f02c2aa87abef6f0a2cb48de3055
check config/hotel.php 4cdfed1b3e2c8f3e0a8b3af47d508f14aa493bb0
check docker-compose.yml a11da25421417d26ef716c1a87e1f7153aedf1b6
check docs/openapi.yaml 986d537e3047b2f2b5040f421856bcb095ad516e
check phpunit.xml b6760e523a5c800ac356d6a09b9d7dccae6c4ca3
if [ -n "$changed_by_you" ]; then
  echo "These files differ from what p12.sh left, so they were not replaced:"
  for f in $changed_by_you; do echo "  $f"; done
  echo "Show me 'git diff' of them, or put them back with 'git checkout -- <file>' if the changes are not yours."
  exit 1
fi
mkdir -p app/Api/Commit app/Hotel/Payments/Internal bin database/migrations db docs tests/Feature tests/Unit tools
cat > .env.example <<'P12B_FILE_EOF'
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
HOTEL_PAYMENTS=postgres     # P12b: postgres (two-phase commit with hotel_payments) | memory | simulated
HOTEL_PAYMENTS_DATABASE=hotel_payments  # P12b: bash bin/payments.sh setup creates it (docker: HOTEL_PAYMENTS_PORT=5435, HOTEL_PAYMENTS_DATABASE=payments)
P12B_FILE_EOF
echo "Wrote .env.example"
cat > README.md <<'P12B_FILE_EOF'
# Hotel booking

The course project of the software design practices P03–P12b: a small hotel takes bookings on its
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
| P12b | A deposit of 120 EUR a night in a second database (payments), committed with the booking by two-phase commit; 402 DepositDeclined, 503 NotBooked; the coordinator killed between the phases and finished by hand | `bin/payments.sh`, `docs/two-databases.md`, `docs/two-phase-cost.md`, `docs/adr-007-two-phase-commit.md` |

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
bash bin/payments.sh setup       # P12b: max_prepared_transactions = 10, the hotel_payments database
bash bin/payments.sh check|prepared|balances|stop|start|reset|psql|hotel   # P12b experiments
php tools/commit_cost.php        # P12b Step 4: one after the other vs two-phase commit, 200 times each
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
| `HOTEL_PAYMENTS` | `postgres` | where deposits are taken: `postgres` (two-phase commit), `memory`, `simulated` (always paid; the tests) |
| `HOTEL_PAYMENTS_DATABASE` | `hotel_payments` | the payments database (`HOTEL_PAYMENTS_HOST`/`_PORT` default to `DB_HOST`/`DB_PORT`) |
| `HOTEL_CRASH_BETWEEN_PHASES` | off | `1` stops the app after the decision, before phase two (P12b Step 5; with `php artisan serve --no-reload`) |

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
P12B_FILE_EOF
echo "Wrote README.md"
cat > app/Api/CountingReservationStore.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api;

use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;

/**
 * Passes every call on to the real store and counts it: each call is one question to the database.
 * BookingService does not notice and does not change (the decorator idea from P04).
 */
final class CountingReservationStore implements ReservationStore
{
    public function __construct(
        private readonly ReservationStore $store,
        private readonly Stats $stats,
    ) {
    }

    public function count(): int
    {
        $this->stats->add('databaseQueries');

        return $this->store->count();
    }

    public function hasOverlap(Room $room, DateRange $stay): bool
    {
        $this->stats->add('databaseQueries');

        return $this->store->hasOverlap($room, $stay);
    }

    public function save(Reservation $reservation): void
    {
        $this->stats->add('databaseQueries');
        $this->store->save($reservation);
    }

    public function discard(Reservation $reservation): void
    {
        $this->store->discard($reservation);
    }

    public function find(string $code): ?Reservation
    {
        $this->stats->add('databaseQueries');

        return $this->store->find($code);
    }

    public function countConfirmed(Room $room, DateRange $stay): int
    {
        $this->stats->add('databaseQueries');

        return $this->store->countConfirmed($room, $stay);
    }

    /** Counted as one call; the real store may send several statements (see docs/p09-protect-the-last-seat.md). */
    public function placeIfFree(Reservation $reservation, ConcurrencyStrategy $strategy, Pause $pause): bool
    {
        $this->stats->add('databaseQueries');

        return $this->store->placeIfFree($reservation, $strategy, $pause);
    }
}
P12B_FILE_EOF
echo "Wrote app/Api/CountingReservationStore.php"
cat > app/Hotel/Payments/Internal/SimulatedPaymentService.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;

/**
 * Simulated: no account and no database. A positive amount is Paid; anything else is Declined.
 * HOTEL_PAYMENTS=simulated - the tests written before P12b, which book with any e-mail address.
 */
final class SimulatedPaymentService implements PaymentService
{
    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus
    {
        return $amountCents > 0 ? PaymentStatus::Paid : PaymentStatus::Declined;
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Payments/Internal/SimulatedPaymentService.php"
cat > app/Hotel/Payments/PaymentService.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

/**
 * Payments' public contract. P12b: a booking takes its deposit through it, from the guest's account.
 * The amount is in cents (12000 = 120.00 EUR).
 */
interface PaymentService
{
    /**
     * Takes the deposit for one reservation from the guest's account.
     *
     * Declined when the guest has no account or not enough money in it: nothing is taken then.
     * Unavailable when the payments database did not answer: nothing is known about the money.
     */
    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus;
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Payments/PaymentService.php"
cat > app/Hotel/Payments/PaymentStatus.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

enum PaymentStatus: string
{
    case Paid = 'Paid';
    case Declined = 'Declined';
    // P12b: the payments database did not answer, so nothing is known about the money.
    case Unavailable = 'Unavailable';
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Payments/PaymentStatus.php"
cat > app/Hotel/Reservations/BookingOutcome.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

enum BookingOutcome: string
{
    case Accepted = 'Accepted';
    case Unavailable = 'Unavailable';
    case InvalidDates = 'InvalidDates';
    // P12b: the guest's account cannot pay the deposit.
    case DepositDeclined = 'DepositDeclined';
    // P12b: the payments database did not answer.
    case PaymentsUnavailable = 'PaymentsUnavailable';
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/BookingOutcome.php"
cat > app/Hotel/Reservations/BookingResult.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use Stringable;

/** What Reserve returns: an outcome, plus the reservation id when something was saved. */
final readonly class BookingResult implements Stringable
{
    private function __construct(
        public BookingOutcome $outcome,
        public ?string $reservationCode = null,
        public bool $notificationFailed = false,
    ) {
    }

    public static function accepted(string $reservationCode, bool $notificationFailed = false): self
    {
        return new self(BookingOutcome::Accepted, $reservationCode, $notificationFailed);
    }

    public static function unavailable(): self
    {
        return new self(BookingOutcome::Unavailable);
    }

    public static function invalidDates(): self
    {
        return new self(BookingOutcome::InvalidDates);
    }

    public static function depositDeclined(): self
    {
        return new self(BookingOutcome::DepositDeclined);
    }

    public static function paymentsUnavailable(): self
    {
        return new self(BookingOutcome::PaymentsUnavailable);
    }

    public function isAccepted(): bool
    {
        return $this->outcome === BookingOutcome::Accepted;
    }

    public function __toString(): string
    {
        return $this->reservationCode === null
            ? $this->outcome->value
            : $this->outcome->value . ' ' . $this->reservationCode;
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/BookingResult.php"
cat > app/Hotel/Reservations/BookingService.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;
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
 *
 * P12b: a booking takes a deposit of 120 EUR a night through the Payments contract. No payment service
 * (the demo and the tests written before P12b) means no deposit.
 */
final class BookingService
{
    /** P12b: what a booking takes from the guest's account, per night, in cents. Not given back on a cancel (ADR-007). */
    public const DEPOSIT_PER_NIGHT_CENTS = 12000;

    public function __construct(
        private readonly RoomCatalog $rooms,
        private readonly ReservationStore $store,
        private readonly NotificationSender $notifications,
        private readonly Pause $pause,
        private readonly ConcurrencyStrategy $strategy = ConcurrencyStrategy::RowLock,
        private readonly ?PaymentService $payments = null,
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

        // P12b: the deposit. The sheet takes it before the save; here the reservation's code (R101) comes
        // from the INSERT, so it is taken right after, and a booking whose deposit was not paid is
        // discarded at once. In PostgreSQL both writes sit in open transactions in two databases, and
        // the unit of work in HotelApiController commits them both or neither.
        if ($this->payments !== null) {
            $paid = $this->payments->takeDeposit(
                $reservation->code,
                (string) $guest->email,
                self::DEPOSIT_PER_NIGHT_CENTS * $stay->nights(),
            );

            if ($paid !== PaymentStatus::Paid) {
                $this->store->discard($reservation);

                return $paid === PaymentStatus::Declined
                    ? BookingResult::depositDeclined()
                    : BookingResult::paymentsUnavailable();
            }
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
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/BookingService.php"
cat > app/Hotel/Reservations/DateRange.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use Carbon\CarbonImmutable;
use Carbon\CarbonInterface;

/**
 * The stay: check-in day included, check-out day excluded (half-open).
 *
 * Value object: immutable and defined only by its dates.
 * The overlap rule is written here and nowhere else.
 */
final class DateRange
{
    public readonly CarbonImmutable $checkIn;

    public readonly CarbonImmutable $checkOut;

    public function __construct(CarbonInterface|string $checkIn, CarbonInterface|string $checkOut)
    {
        $this->checkIn = CarbonImmutable::parse($checkIn)->startOfDay();
        $this->checkOut = CarbonImmutable::parse($checkOut)->startOfDay();
    }

    /** P12b: the nights of the stay - what the deposit is counted in. 12-14 November is 2. */
    public function nights(): int
    {
        return max(0, (int) $this->checkIn->diffInDays($this->checkOut));
    }

    public function isValid(): bool
    {
        return $this->checkOut->greaterThan($this->checkIn);
    }

    /** Two stays overlap when they share at least one night. */
    public function overlaps(self $other): bool
    {
        return $this->checkIn->lessThan($other->checkOut)
            && $other->checkIn->lessThan($this->checkOut);
    }

    public function label(): string
    {
        return $this->checkIn->format('j F') . ' - ' . $this->checkOut->format('j F');
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/DateRange.php"
cat > app/Hotel/Reservations/Internal/EloquentReservationStore.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal;

use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Reservations\ReservationStatus;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;
use Illuminate\Database\DeadlockException;
use Illuminate\Database\Eloquent\Collection;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;

/**
 * PostgreSQL implementation of the store.
 *
 * The overlap rule is NOT repeated in SQL: we load the room's reservations and ask each one
 * Reservation::blocks(), which asks DateRange::overlaps(). One rule, one place.
 *
 * P09: placeIfFree() is the only safe way to book. The exclusion constraint
 * (NoDoubleBookingConstraint) is the last line of defence for every strategy.
 */
final class EloquentReservationStore implements ReservationStore
{
    private const MAX_ATTEMPTS = 3;

    public function count(): int
    {
        return Reservation::query()->count();
    }

    public function hasOverlap(Room $room, DateRange $stay): bool
    {
        return $this->reservationsOf($room)
            ->contains(fn (Reservation $row): bool => $row->blocks($room, $stay));
    }

    public function save(Reservation $reservation): void
    {
        $reservation->save();
    }

    public function discard(Reservation $reservation): void
    {
        $reservation->delete(); // inside the request's transaction, which is rolled back as well
    }

    public function find(string $code): ?Reservation
    {
        $id = Reservation::idFromCode($code);

        if ($id === null) {
            return null;
        }

        return Reservation::query()->with(['guest', 'room'])->find($id);
    }

    public function countConfirmed(Room $room, DateRange $stay): int
    {
        return $this->reservationsOf($room)
            ->filter(fn (Reservation $row): bool => $row->blocks($room, $stay))
            ->count();
    }

    /**
     * Every strategy ends here, so every strategy answers the same way when the database has the last word:
     * - 23P01, the exclusion constraint refused the row: the night is taken, so "not saved" (false -> Unavailable).
     * - 55P03 (lock_timeout) or 40P01 (deadlock): nothing was saved, the room is busy right now -> TooMuchContention.
     * A transaction around the failed statement has already been rolled back by DB::transaction().
     */
    public function placeIfFree(Reservation $reservation, ConcurrencyStrategy $strategy, Pause $pause): bool
    {
        $place = fn (): bool => match ($strategy) {
            ConcurrencyStrategy::Unprotected => $this->unprotected($reservation, $pause),
            ConcurrencyStrategy::AtomicInsert => $this->atomicInsert($reservation, $pause),
            ConcurrencyStrategy::Optimistic => $this->optimistic($reservation, $pause),
            ConcurrencyStrategy::RowLock => $this->rowLock($reservation, $pause),
        };

        try {
            // P11: inside the request's transaction (a booking with an Idempotency-Key) the strategy
            // runs in a SAVEPOINT - Laravel turns a nested DB::transaction() into one. A refused INSERT
            // (23P01) then rolls back only itself, and the transaction that holds the claimed key stays
            // usable, so the key can be released and the answer is a clean 409.
            return DB::transactionLevel() > 0 ? DB::transaction($place, 1) : $place();
        } catch (DeadlockException $failure) {
            // A deadlock inside a savepoint: Laravel reports it as DeadlockException, not QueryException.
            throw new TooMuchContention(
                'Room ' . $reservation->room_id . ' is busy with another booking right now; nothing was saved.',
                0,
                $failure,
            );
        } catch (QueryException $failure) {
            if ($this->isExclusionViolation($failure)) {
                $reservation->exists = false;
                $reservation->setAttribute('id', null);

                return false;
            }

            if ($this->isLockTimeout($failure) || $this->isDeadlock($failure)) {
                throw new TooMuchContention(
                    'Room ' . $reservation->room_id . ' is busy with another booking right now; nothing was saved.',
                    0,
                    $failure,
                );
            }

            throw $failure;
        }
    }

    /** Version 1, kept to show the bug: check ... gap ... save. */
    private function unprotected(Reservation $reservation, Pause $pause): bool
    {
        if ($this->hasOverlap($this->roomOf($reservation), $reservation->stay())) {
            return false;
        }

        $pause->wait();
        $reservation->save();

        return true;
    }

    /**
     * Repair 1 · atomic conditional insert: the check and the save are ONE statement, so there is no
     * gap in our code. Honest limit: under READ COMMITTED two such statements that run at the same
     * instant can both see "no clash" (neither sees the other's uncommitted row). What stops the
     * second one is the exclusion constraint: it waits for the first, then refuses (23P01).
     * That refusal is treated as "taken".
     * Found while testing: two truly simultaneous inserts can also DEADLOCK on the constraint (40P01).
     * PostgreSQL rolls one back; that is safe to repeat, and the repeat sees the committed winner.
     */
    private function atomicInsert(Reservation $reservation, Pause $pause): bool
    {
        $pause->wait(); // a slow request BEFORE the statement changes nothing: the statement itself decides

        $stay = $reservation->stay();

        $attempt = 0;

        do {
            $attempt++;
            $retry = false;

            try {
                $rows = DB::select(<<<'SQL'
                    INSERT INTO reservations (guest_id, room_id, check_in, check_out, status, created_at, updated_at)
                    SELECT ?::bigint, ?::bigint, ?::date, ?::date, ?::varchar, NOW(), NOW()
                    WHERE NOT EXISTS (
                        SELECT 1 FROM reservations
                        WHERE room_id = ?::bigint AND status = ?::varchar
                          AND check_in < ?::date AND check_out > ?::date
                    )
                    RETURNING id
                    SQL, [
                    $reservation->guest_id,
                    $reservation->room_id,
                    $stay->checkIn->toDateString(),
                    $stay->checkOut->toDateString(),
                    ReservationStatus::Confirmed->value,
                    $reservation->room_id,
                    ReservationStatus::Confirmed->value,
                    $stay->checkOut->toDateString(),
                    $stay->checkIn->toDateString(),
                ]);
            } catch (QueryException $failure) {
                if ($this->isExclusionViolation($failure)) {
                    return false;
                }

                if (! $this->isDeadlock($failure) || $attempt >= self::MAX_ATTEMPTS) {
                    throw $failure;
                }

                $retry = true; // we were the deadlock victim and were rolled back: ask again, the winner is committed by now
            }
        } while ($retry);

        if ($rows === []) {
            return false;
        }

        $reservation->setAttribute('id', (int) $rows[0]->id);
        $reservation->exists = true;
        $reservation->syncOriginal();

        return true;
    }

    /**
     * Repair 2 · optimistic version check: read the room's version, check, then bump the version in the
     * same transaction as the save, but only WHERE version is still the one we read. Zero rows changed
     * means someone booked this room in between: read again, check again (retry).
     */
    private function optimistic(Reservation $reservation, Pause $pause): bool
    {
        $room = $this->roomOf($reservation);
        $stay = $reservation->stay();

        for ($attempt = 1; $attempt <= self::MAX_ATTEMPTS; $attempt++) {
            $version = (int) DB::table('rooms')->where('id', $reservation->room_id)->value('version');

            if ($this->hasOverlap($room, $stay)) {
                return false;
            }

            $pause->wait();

            $saved = DB::transaction(function () use ($reservation, $version): bool {
                $bumped = DB::table('rooms')
                    ->where('id', $reservation->room_id)
                    ->where('version', $version)
                    ->update(['version' => $version + 1]);

                if ($bumped === 0) {
                    return false; // conflict: another booking changed this room first
                }

                $reservation->save();

                return true;
            });

            if ($saved) {
                return true;
            }
        }

        throw new TooMuchContention('Room ' . $reservation->room_id . ' changed on every one of ' . self::MAX_ATTEMPTS . ' attempts.');
    }

    /**
     * Repair 3 · short row-lock transaction: lock the room's row, check, save, commit.
     * A second request for the same room waits at the lock, then checks AFTER the first one committed,
     * so it sees the new booking. Keep the transaction short: nothing slow (email!) happens inside it.
     */
    private function rowLock(Reservation $reservation, Pause $pause): bool
    {
        $room = $this->roomOf($reservation);
        $stay = $reservation->stay();

        return DB::transaction(function () use ($reservation, $room, $stay, $pause): bool {
            DB::statement("SET LOCAL lock_timeout = '5s'"); // never wait forever
            DB::table('rooms')->where('id', $reservation->room_id)->lockForUpdate()->first();

            if ($this->hasOverlap($room, $stay)) {
                return false;
            }

            $pause->wait();
            $reservation->save();

            return true;
        });
    }

    private function roomOf(Reservation $reservation): Room
    {
        return (new Room())->forceFill(['id' => $reservation->room_id]);
    }

    private function isExclusionViolation(QueryException $failure): bool
    {
        return (string) $failure->getCode() === NoDoubleBookingConstraint::SQLSTATE
            || str_contains($failure->getMessage(), NoDoubleBookingConstraint::NAME);
    }

    /** SQLSTATE 55P03: the lock was not granted within lock_timeout (5 s in rowLock). */
    private function isLockTimeout(QueryException $failure): bool
    {
        return (string) $failure->getCode() === '55P03';
    }

    /** SQLSTATE 40P01: PostgreSQL picked this statement as the deadlock victim and rolled it back. */
    private function isDeadlock(QueryException $failure): bool
    {
        return (string) $failure->getCode() === '40P01';
    }

    /** @return Collection<int, Reservation> */
    private function reservationsOf(Room $room): Collection
    {
        return Reservation::query()->where('room_id', $room->getKey())->get();
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/Internal/EloquentReservationStore.php"
cat > app/Hotel/Reservations/Internal/InMemoryReservationStore.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal;

use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;

/** Keeps reservations in an array: no database needed. Used by fast tests. */
final class InMemoryReservationStore implements ReservationStore
{
    /** @var array<int, Reservation> keyed by reservation id */
    private array $rows = [];

    public function count(): int
    {
        return count($this->rows);
    }

    public function hasOverlap(Room $room, DateRange $stay): bool
    {
        foreach ($this->rows as $row) {
            if ($row->blocks($room, $stay)) {
                return true;
            }
        }

        return false;
    }

    public function save(Reservation $reservation): void
    {
        if ($reservation->getKey() === null) {
            $reservation->setAttribute('id', $this->count() + 1);
        }

        $this->rows[(int) $reservation->getKey()] = $reservation;
    }

    public function discard(Reservation $reservation): void
    {
        unset($this->rows[(int) $reservation->getKey()]);
    }

    public function find(string $code): ?Reservation
    {
        $id = Reservation::idFromCode($code);

        return $id === null ? null : ($this->rows[$id] ?? null);
    }

    public function countConfirmed(Room $room, DateRange $stay): int
    {
        return count(array_filter(
            $this->rows,
            static fn (Reservation $row): bool => $row->blocks($room, $stay),
        ));
    }

    /**
     * SIMULATION, not a database: PHP runs one thing at a time, so the three protected strategies
     * have no gap to protect and just check and save. Only Unprotected pauses between the two steps,
     * which lets Fibers interleave and double-book. Real protection is tested in ConcurrentBookingTest.
     */
    public function placeIfFree(Reservation $reservation, ConcurrencyStrategy $strategy, Pause $pause): bool
    {
        $room = (new Room())->forceFill(['id' => $reservation->room_id]);

        if ($this->hasOverlap($room, $reservation->stay())) {
            return false;
        }

        if ($strategy === ConcurrencyStrategy::Unprotected) {
            $pause->wait();
        }

        $this->save($reservation);

        return true;
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/Internal/InMemoryReservationStore.php"
cat > app/Hotel/Reservations/ReservationStore.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;

/** Where reservations are kept. BookingService depends on this interface, not on the database. */
interface ReservationStore
{
    public function count(): int;

    public function hasOverlap(Room $room, DateRange $stay): bool;

    public function save(Reservation $reservation): void;

    public function find(string $code): ?Reservation;

    public function countConfirmed(Room $room, DateRange $stay): int;

    /**
     * P09 · Check that no Confirmed booking shares a night AND save, as one safe step.
     * Returns true when the reservation was saved, false when a night was already taken.
     * The pause is the "slow step" between the check and the save (zero in normal runs).
     */
    public function placeIfFree(Reservation $reservation, ConcurrencyStrategy $strategy, Pause $pause): bool;

    /**
     * P12b · Takes back a reservation placeIfFree() just saved, because its deposit was not paid.
     * In PostgreSQL the unit of work rolls the whole request back anyway; a list in memory has no
     * transaction, so without this a declined deposit would leave the booking behind there.
     */
    public function discard(Reservation $reservation): void;
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Reservations/ReservationStore.php"
cat > app/Http/Controllers/HotelApiController.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Http\Controllers;

use App\Api\AvailabilityCache;
use App\Api\Commit\Outcome;
use App\Api\Commit\PostgresParticipant;
use App\Api\Commit\TwoPhaseCommit;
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
        private readonly TwoPhaseCommit $coordinator,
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

        // P11: a request with an Idempotency-Key claims it first; one without books as P10 did. has(), not
        // header(): an empty header is still a key. P12b: either way the booking and its deposit are
        // written in open transactions in two databases, and the unit of work commits both or neither.
        $answer = $this->inUnitOfWork(fn (): JsonResponse => $request->headers->has('Idempotency-Key')
            ? $this->reserveOnce(
                (string) $request->headers->get('Idempotency-Key'),
                RequestHash::of($body['guestName'], $body['guestEmail'], $body['room'], $body['checkIn'], $body['checkOut']),
                $guest,
                $room,
                $stay,
            )
            : $this->reserveNow($guest, $room, $stay));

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
    /**
     * One booking request, as one unit of work (P11, then P12b).
     *
     * The hotel transaction is opened here; the payments transaction is opened by the payment service
     * on the first deposit, so a request that took none never touches the payments database.
     *   - not 2xx                 roll back both: a refused booking leaves no key, no row, no money taken
     *   - 2xx, no deposit         commit the hotel database alone (a retry answered from its key)
     *   - 2xx with a deposit      two databases changed: two-phase commit, named after the reservation
     */
    private function inUnitOfWork(callable $work): JsonResponse
    {
        $hotel = DB::connection();
        $payments = DB::connection('payments'); // only an object: it connects when a deposit is taken
        $hotel->beginTransaction();

        try {
            $answer = $work();
        } catch (Throwable $failure) {
            $this->rollBackBoth($hotel, $payments);

            throw $failure;
        }

        if (! $answer->isSuccessful()) {
            $this->rollBackBoth($hotel, $payments);

            return $answer;
        }

        if ($payments->transactionLevel() === 0) {
            $hotel->commit();

            return $answer;
        }

        // P12b: two databases changed. They commit together, or neither does.
        try {
            $outcome = $this->coordinator->commit((string) $answer->getData(true)['id'], [
                new PostgresParticipant('booking', $hotel, DB::connection('hotel_commits')),
                new PostgresParticipant('payment', $payments, DB::connection('payments_commits')),
            ]);
        } finally {
            $this->rollBackBoth($hotel, $payments); // a participant never asked still has its transaction open
        }

        return $outcome === Outcome::Committed
            ? $answer
            : Problem::response(503, 'NotBooked', 'The two databases could not both promise to commit, so nothing was booked.');
    }

    private function rollBackBoth(\Illuminate\Database\Connection $hotel, \Illuminate\Database\Connection $payments): void
    {
        if ($hotel->transactionLevel() > 0) {
            $hotel->rollBack(0);
        }

        if ($payments->transactionLevel() > 0) {
            try {
                $payments->rollBack(0);
            } catch (Throwable) {
                DB::purge('payments'); // the payments database is gone: its session ends, and so does its transaction
            }
        }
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
            BookingOutcome::DepositDeclined => Problem::response(402, 'DepositDeclined', 'The deposit for this stay could not be taken.'),
            BookingOutcome::PaymentsUnavailable => Problem::response(503, 'NotBooked', 'The payments database did not answer, so nothing was booked.'),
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
P12B_FILE_EOF
echo "Wrote app/Http/Controllers/HotelApiController.php"
cat > app/Providers/HotelServiceProvider.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Providers;

use App\Api\AvailabilityCache;
use App\Api\Commit\PostgresDecisionLog;
use App\Api\Commit\TwoPhaseCommit;
use App\Api\CountingReservationStore;
use App\Api\KeyValueStore;
use App\Api\LaravelKeyValueStore;
use App\Api\Reads\DatabaseReads;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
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
use App\Hotel\Payments\Internal\InMemoryPaymentService;
use App\Hotel\Payments\Internal\PostgresPaymentService;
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
use App\Hotel\Support\Pause;
use App\Hotel\Support\SleepPause;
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
        // P12b: HOTEL_PAYMENTS=postgres (default) | memory | simulated. One per process: the PostgreSQL one
        // keeps nothing between requests - its transaction lives on the `payments` connection.
        $this->app->singleton(PaymentService::class, fn ($app): PaymentService => match ((string) config('hotel.payments', 'postgres')) {
            'memory' => new InMemoryPaymentService(),
            'simulated' => new SimulatedPaymentService(),
            default => new PostgresPaymentService($app->make('db')),
        });

        // P12b: the coordinator's own connections, one per database - copies of the request's ones under
        // another name. COMMIT PREPARED may not run inside a transaction, and the decision must be committed
        // on its own, before anybody is told; neither may wait behind a request's open transaction.
        config([
            'database.connections.hotel_commits' => config('database.connections.' . config('database.default')),
            'database.connections.payments_commits' => config('database.connections.payments'),
        ]);
        $this->app->singleton(TwoPhaseCommit::class, fn ($app): TwoPhaseCommit => new TwoPhaseCommit(
            new PostgresDecisionLog($app->make('db')->connection('hotel_commits')),
            static function (string $job): void {
                // Step 5: the coordinator dies after the decision is written and before anybody is told.
                // SIGKILL stops the process the way a crash does: nothing unwinds, nothing more is sent.
                if (! config('hotel.crash_between_phases')) {
                    return;
                }

                error_log("HOTEL_CRASH_BETWEEN_PHASES: booking-{$job} and payment-{$job} are prepared and the decision "
                    . 'is written; stopping before either database is told.');
                function_exists('posix_kill') ? posix_kill(getmypid(), 9) : exit(1);
            },
        ));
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
P12B_FILE_EOF
echo "Wrote app/Providers/HotelServiceProvider.php"
cat > bin/replica.sh <<'P12B_FILE_EOF'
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
P12B_FILE_EOF
echo "Wrote bin/replica.sh"
cat > config/database.php <<'P12B_FILE_EOF'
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

        // P12b: the payments database - not a copy of the hotel database, a different database that holds
        // the guests' money and commits on its own (bin/payments.sh setup, or the payments service in
        // docker-compose.yml). A stopped one answers within 2 s, so a booking is refused instead of hanging.
        'payments' => [
            'driver' => 'pgsql',
            'host' => env('HOTEL_PAYMENTS_HOST', env('DB_HOST', '127.0.0.1')),
            'port' => env('HOTEL_PAYMENTS_PORT', env('DB_PORT', '5432')),
            'database' => env('HOTEL_PAYMENTS_DATABASE', 'hotel_payments'),
            'username' => env('DB_USERNAME', 'root'),
            'password' => env('DB_PASSWORD', ''),
            'charset' => env('DB_CHARSET', 'utf8'),
            'prefix' => '',
            'prefix_indexes' => true,
            'search_path' => 'public',
            'sslmode' => env('DB_SSLMODE', 'prefer'),
            'options' => [PDO::ATTR_TIMEOUT => 2],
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
P12B_FILE_EOF
echo "Wrote config/database.php"
cat > config/hotel.php <<'P12B_FILE_EOF'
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

    // P12b: where deposits are taken. postgres = the payments database, committed together with the
    // booking by two-phase commit; memory = the four guests' accounts in an array; simulated = always
    // paid, no account (the tests written before P12b).
    'payments' => env('HOTEL_PAYMENTS', 'postgres'),

    // P12b Step 5: 1 stops the app right after the decision is written, before either database is told.
    // artisan serve passes shell variables to the server only with --no-reload.
    'crash_between_phases' => (bool) env('HOTEL_CRASH_BETWEEN_PHASES', false),
];
P12B_FILE_EOF
echo "Wrote config/hotel.php"
cat > docker-compose.yml <<'P12B_FILE_EOF'
# The hotel booking app's database, its replica, the payments database and the cache. Start: docker compose up -d   Stop: docker compose down
# Host ports: PostgreSQL 5433 (never clashes with a PostgreSQL already installed on your Mac, 5432),
# the P12 replica 5434, Redis 6379. Change them with HOTEL_DB_PORT / HOTEL_REPLICA_PORT / HOTEL_REDIS_PORT.
# The matching .env lines are in .env.example (DB_PORT=5433, DB_DATABASE=hotel, CACHE_STORE=redis).
# Without Docker, bin/replica.sh makes the same replica from a PostgreSQL installed on the laptop.
services:
  db:
    image: postgres:18
    # P12: pg_hba.conf lets the replica in; the slot keeps at most 1 GB of changes for a stopped replica.
    # P12b: up to 10 prepared transactions at a time. The default is 0, which refuses PREPARE TRANSACTION.
    command: postgres -c hba_file=/etc/postgresql/pg_hba.conf -c max_slot_wal_keep_size=1GB -c max_prepared_transactions=10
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
        # P12b: a replica must allow at least as many prepared transactions as db, or it stops replaying.
        exec postgres -c max_prepared_transactions=10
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

  # P12b: the payments database - not a copy of db, a different database that commits on its own.
  # Host port 5435 (5434 is the replica). Its .env lines: HOTEL_PAYMENTS_PORT=5435, HOTEL_PAYMENTS_DATABASE=payments.
  payments:
    image: postgres:18
    command: postgres -c max_prepared_transactions=10
    environment:
      POSTGRES_DB: payments
      POSTGRES_USER: hotel
      POSTGRES_PASSWORD: hotel       # for your laptop only
    ports:
      - "${HOTEL_PAYMENTS_PORT:-5435}:5432"
    healthcheck:
      test: pg_isready -U hotel -d payments
      interval: 1s
      retries: 120
    volumes:
      - ./db/payments.sql:/docker-entrypoint-initdb.d/payments.sql:ro   # runs once, on the first start
      - payments-data:/var/lib/postgresql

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
  payments-data:
P12B_FILE_EOF
echo "Wrote docker-compose.yml"
cat > docs/openapi.yaml <<'P12B_FILE_EOF'
openapi: 3.1.0
info:
  title: Hotel booking API
  version: 1.6.0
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
        "402":
          description: DepositDeclined when the guest's account cannot pay the deposit, 120 EUR a night (P12b). Nothing is booked and nothing is taken.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
              example: { title: DepositDeclined, status: 402, detail: The deposit for this stay could not be taken. }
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
          description: Busy - too many bookings for this room at the same moment (lock timeout, deadlock or every optimistic attempt lost); try again after Retry-After seconds. NotBooked (P12b) - the payments database did not answer, or the two databases could not both promise to commit. Either way nothing is booked and nothing is taken, and the same request can be sent again.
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
          enum: [Unavailable, InvalidDates, UnknownRoom, InvalidRequest, NotFound, Busy, IdempotencyKeyReused, DepositDeclined, NotBooked]
          description: The error's name. Clients compare this value; detail is a sentence for people and may change. New titles can be added in a later version, so treat a title you do not know as a generic error for its status code.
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
P12B_FILE_EOF
echo "Wrote docs/openapi.yaml"
cat > phpunit.xml <<'P12B_FILE_EOF'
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
        <env name="HOTEL_PAYMENTS" value="simulated"/>
        <env name="HOTEL_PAYMENTS_DATABASE" value="hotel_payments_test"/>
        <env name="HOTEL_EMAIL_SECONDS" value="0"/>
        <env name="SESSION_DRIVER" value="array"/>
        <env name="PULSE_ENABLED" value="false"/>
        <env name="TELESCOPE_ENABLED" value="false"/>
        <env name="NIGHTWATCH_ENABLED" value="false"/>
    </php>
</phpunit>
P12B_FILE_EOF
echo "Wrote phpunit.xml"
cat > app/Api/Commit/DecisionLog.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

/** P12b: the coordinator's notebook - the decisions table. */
interface DecisionLog
{
    /** Writes and commits the decision ('commit' or 'abort') for one job. False when it may not be written. */
    public function write(string $job, string $decision): bool;
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/DecisionLog.php"
cat > app/Api/Commit/DecisionNotWritten.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

use RuntimeException;

/** P12b: every participant promised, and the decision could not be written: a person finishes it. */
final class DecisionNotWritten extends RuntimeException
{
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/DecisionNotWritten.php"
cat > app/Api/Commit/Outcome.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

/** P12b: how a two-phase commit ended. */
enum Outcome: string
{
    case Committed = 'committed';
    case Aborted = 'aborted';
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/Outcome.php"
cat > app/Api/Commit/Participant.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

/**
 * P12b: one database in a two-phase commit, holding one request's open transaction.
 * Its global transaction is "<name>-<job>": booking-R101, payment-R101.
 */
interface Participant
{
    public function name(): string;

    /** PREPARE TRANSACTION: keep the work and the locks, and promise to be able to finish. True = yes. */
    public function prepare(string $gid): bool;

    /** COMMIT PREPARED. False when it did not go through: the job is then finished by hand, never undone. */
    public function commitPrepared(string $gid): bool;

    /** ROLLBACK PREPARED, when a promise of ours may exist under this name. */
    public function rollbackPrepared(string $gid): void;
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/Participant.php"
cat > app/Api/Commit/PostgresDecisionLog.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

use Illuminate\Database\Connection;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12b: the coordinator's log - the decisions table in the hotel database.
 *
 * Each decision is its own short transaction on the coordinator's own connection (hotel_commits), so it
 * is committed - and readable by anybody - before either database is told to finish.
 */
final class PostgresDecisionLog implements DecisionLog
{
    public function __construct(private readonly Connection $commits)
    {
    }

    public function write(string $job, string $decision): bool
    {
        try {
            $this->commits->insert('INSERT INTO decisions (reservation_id, decision) VALUES (?, ?)', [$job, $decision]);

            return true;
        } catch (QueryException|PDOException $error) {
            error_log("The decision {$decision} for {$job} was not written (" . strtok($error->getMessage(), "\n") . ').');

            return false;
        }
    }
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/PostgresDecisionLog.php"
cat > app/Api/Commit/PostgresParticipant.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

use Illuminate\Database\Connection;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12b: one PostgreSQL database in a two-phase commit.
 *
 * $request is the request's own connection, with its transaction open: PREPARE TRANSACTION turns that
 * transaction into a promise. $commits is the coordinator's own connection to the same database:
 * COMMIT PREPARED may not run inside a transaction block, and must never wait behind a request.
 */
final class PostgresParticipant implements Participant
{
    /** SQLSTATE 42704: there is no prepared transaction with that name. */
    private const UNDEFINED_OBJECT = '42704';

    /** True when PostgreSQL itself answered PREPARE with an error: then this transaction made no promise. */
    private bool $answeredNo = false;

    public function __construct(
        private readonly string $name,
        private readonly Connection $request,
        private readonly Connection $commits,
    ) {
    }

    public function name(): string
    {
        return $this->name;
    }

    public function prepare(string $gid): bool
    {
        try {
            // $gid is built from a reservation code the sequence handed out (R101), never from the request body.
            $this->request->unprepared("PREPARE TRANSACTION '{$gid}'");

            return true;
        } catch (QueryException|PDOException $error) {
            $state = (string) $error->getCode();
            $this->answeredNo = $state !== '' && ! str_starts_with($state, '08') && ! str_starts_with($state, '57');
            error_log("{$gid} did not promise (" . self::oneLine($error) . ').');

            return false;
        } finally {
            // After PREPARE (or a failed one, which PostgreSQL turns into a ROLLBACK) the session has no
            // transaction any more. Laravel still counts one; rollBack() only resets its count, because
            // PDO sees no transaction to roll back.
            $this->request->rollBack(0);
        }
    }

    public function commitPrepared(string $gid): bool
    {
        try {
            $this->commits->unprepared("COMMIT PREPARED '{$gid}'");

            return true;
        } catch (QueryException|PDOException $error) {
            error_log("COMMIT PREPARED '{$gid}' failed (" . self::oneLine($error) . ').');

            return false;
        }
    }

    public function rollbackPrepared(string $gid): void
    {
        if ($this->answeredNo) {
            // It said no out loud, so there is no promise of ours under this name - and undoing the
            // name could undo somebody else's job. Only a lost answer may hide a promise that landed.
            return;
        }

        try {
            $this->commits->unprepared("ROLLBACK PREPARED '{$gid}'");
        } catch (QueryException|PDOException $error) {
            if ((string) $error->getCode() !== self::UNDEFINED_OBJECT) {
                error_log("Not finished: ROLLBACK PREPARED '{$gid}' failed (" . self::oneLine($error) . '); undo it by hand.');
            }
        }
    }

    private static function oneLine(\Throwable $error): string
    {
        return strtok($error->getMessage(), "\n") ?: $error::class;
    }
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/PostgresParticipant.php"
cat > app/Api/Commit/TwoPhaseCommit.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api\Commit;

use Closure;

/**
 * P12b: the coordinator. Commits the work every participant holds for one job, or none of it:
 *
 *   phase one   PREPARE TRANSACTION on each participant - everybody promises, or nobody commits
 *   decision    one row in the decisions table, committed before anybody is told
 *   phase two   COMMIT PREPARED on each - never undone once the decision is written
 */
final class TwoPhaseCommit
{
    /** @var Closure(string): void */
    private readonly Closure $betweenPhases;

    /** @var Closure(string): void */
    private readonly Closure $say;

    /**
     * @param  (Closure(string): void)|null  $betweenPhases  called after the decision is written and before
     *                                                      anybody is told; HOTEL_CRASH_BETWEEN_PHASES stops the process there
     * @param  (Closure(string): void)|null  $say  where "Not finished" lines go (the log, in the app)
     */
    public function __construct(
        private readonly DecisionLog $log,
        ?Closure $betweenPhases = null,
        ?Closure $say = null,
    ) {
        $this->betweenPhases = $betweenPhases ?? static function (string $job): void {
        };
        $this->say = $say ?? static function (string $line): void {
            error_log($line);
        };
    }

    /** @param  list<Participant>  $participants */
    public function commit(string $job, array $participants): Outcome
    {
        // Phase one: everybody promises, or nobody commits.
        $asked = [];

        foreach ($participants as $participant) {
            $asked[] = $participant;

            if (! $participant->prepare(self::gid($participant, $job))) {
                $this->abort($job, $asked);

                return Outcome::Aborted;
            }
        }

        // The decision, on the coordinator's own connection, before anybody is told. If it cannot be
        // written, it is unknown whether it was: everything stays prepared, and a person decides.
        if (! $this->log->write($job, 'commit')) {
            $names = implode(' and ', array_map(fn (Participant $participant): string => self::gid($participant, $job), $participants));
            ($this->say)("Not finished: {$names} are prepared and the decision for {$job} may not be written; "
                . 'read the decisions table and finish both by hand (docs/two-databases.md).');

            throw new DecisionNotWritten($job);
        }

        ($this->betweenPhases)($job);

        // Phase two: a participant that promised may not refuse, and the decision may not be taken back.
        // One that does not answer is finished later, by hand - never undone.
        foreach ($participants as $participant) {
            $gid = self::gid($participant, $job);

            if (! $participant->commitPrepared($gid)) {
                ($this->say)("Not finished: COMMIT PREPARED '{$gid}' did not go through. The decision is commit, "
                    . 'so finish it by hand (docs/two-databases.md).');
            }
        }

        return Outcome::Committed;
    }

    /** @param  list<Participant>  $asked */
    private function abort(string $job, array $asked): void
    {
        // Nobody was told to commit, so undoing is safe. The row is for people reading the log: with no
        // row at all the answer would be the same, because "commit" is always written first.
        $this->log->write($job, 'abort');

        // Every participant that was asked, the one that said no included: if its answer was lost on the
        // way back, its promise may have landed. A participant that PostgreSQL answered "no" leaves it alone.
        foreach ($asked as $participant) {
            $participant->rollbackPrepared(self::gid($participant, $job));
        }
    }

    private static function gid(Participant $participant, string $job): string
    {
        return $participant->name() . '-' . $job;
    }
}
P12B_FILE_EOF
echo "Wrote app/Api/Commit/TwoPhaseCommit.php"
cat > app/Hotel/Payments/Internal/InMemoryPaymentService.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;

/**
 * P12b: the payments database in an array, for the deposit tests and HOTEL_PAYMENTS=memory.
 *
 * It has no transactions, like InMemoryReservationStore: a deposit taken here stays taken. In
 * PostgreSQL the unit of work rolls the two databases back together.
 */
final class InMemoryPaymentService implements PaymentService
{
    /** The four guests' accounts in cents, as db/payments.sql opens them in the payments database. */
    public const STARTING_BALANCES = [
        'maya@example.com' => 50000,
        'omar@example.com' => 50000,
        'nora@example.com' => 50000,
        'ali@example.com' => 10000,
    ];

    /** @var array<string, int> reservation id -> the deposit taken for it, in cents */
    public array $taken = [];

    /** @param  array<string, int>  $balances  guest e-mail -> balance in cents */
    public function __construct(public array $balances = self::STARTING_BALANCES)
    {
    }

    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus
    {
        $balance = $this->balances[$guestEmail] ?? null;

        if ($balance === null || $balance < $amountCents) {
            return PaymentStatus::Declined;
        }

        $this->balances[$guestEmail] = $balance - $amountCents;
        $this->taken[$reservationId] = $amountCents;

        return PaymentStatus::Paid;
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Payments/Internal/InMemoryPaymentService.php"
cat > app/Hotel/Payments/Internal/PostgresPaymentService.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;
use Illuminate\Database\DatabaseManager;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12b: takes deposits in the payments database (connection `payments`, tables from db/payments.sql),
 * inside a transaction there that this request opens on its first deposit.
 *
 * Nothing here commits. The unit of work in HotelApiController sees that the payments connection has
 * an open transaction, and commits it together with the booking - two-phase commit - or rolls both back.
 */
final class PostgresPaymentService implements PaymentService
{
    public function __construct(
        private readonly DatabaseManager $db,
        private readonly string $connection = 'payments',
    ) {
    }

    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus
    {
        $payments = $this->db->connection($this->connection);
        $amount = number_format($amountCents / 100, 2, '.', '');

        try {
            if ($payments->transactionLevel() === 0) {
                $payments->beginTransaction();
            }

            // Only an account with enough money matches, so a guest who cannot pay changes nothing.
            // The CHECK (balance >= 0) in db/payments.sql would refuse it too; this way it is an
            // answer rather than an error.
            $taken = $payments->affectingStatement(
                'UPDATE accounts SET balance = balance - ? WHERE guest_email = ? AND balance >= ?',
                [$amount, $guestEmail, $amount],
            );

            if ($taken === 0) {
                return PaymentStatus::Declined;
            }

            $payments->insert(
                'INSERT INTO payments (reservation_id, guest_email, amount) VALUES (?, ?, ?)',
                [$reservationId, $guestEmail, $amount],
            );
        } catch (QueryException|PDOException $error) {
            if (! self::unreachable($error)) {
                throw $error; // a real fault - a deadlock, a missing table - and the request answers 500
            }

            // Stopped, or stopped answering: nothing is known about the money, so the booking must not go ahead.
            report($error);
            $this->db->purge($this->connection); // the next request connects afresh

            return PaymentStatus::Unavailable;
        }

        return PaymentStatus::Paid;
    }

    /** SQLSTATE class 08 (connection) or 57 (server shutting down), or a connection that never answered. */
    private static function unreachable(QueryException|PDOException $error): bool
    {
        // A failed connect is a bare PDOException whose code is the driver's (7), not the SQLSTATE: read
        // the SQLSTATE from errorInfo, or from the message, "SQLSTATE[08006] ...".
        $state = (string) ($error->errorInfo[0] ?? (preg_match('/SQLSTATE\[(\w{5})\]/', $error->getMessage(), $found) === 1 ? $found[1] : $error->getCode()));

        return str_starts_with($state, '08') || str_starts_with($state, '57')
            || str_contains($error->getMessage(), 'Connection refused')
            || str_contains($error->getMessage(), 'could not connect')
            || str_contains($error->getMessage(), 'timeout expired')
            || str_contains($error->getMessage(), 'server closed the connection');
    }
}
P12B_FILE_EOF
echo "Wrote app/Hotel/Payments/Internal/PostgresPaymentService.php"
cat > bin/payments.sh <<'P12B_FILE_EOF'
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
#   bash bin/payments.sh balances   the four guests' accounts and the payments taken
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
    payments -c "SELECT guest_email, balance FROM accounts WHERE guest_email NOT LIKE 'guest%' ORDER BY guest_email" \
             -c "SELECT * FROM payments ORDER BY reservation_id"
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
P12B_FILE_EOF
echo "Wrote bin/payments.sh"
cat > database/migrations/2026_12_03_000006_create_decisions_table.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * P12b Step 1: the coordinator's log, in the hotel database. One row per booking that changed both
 * databases, written in its own transaction before either database is told to finish.
 * "commit" means: finish both. No row means nobody was ever told to commit, so undoing both is safe.
 */
return new class extends Migration
{
    public function up(): void
    {
        DB::statement(<<<'SQL'
            CREATE TABLE decisions (
                reservation_id text        PRIMARY KEY,
                decision       text        NOT NULL CHECK (decision IN ('commit', 'abort')),
                decided_at     timestamptz NOT NULL DEFAULT now()
            )
            SQL);
    }

    public function down(): void
    {
        DB::statement('DROP TABLE IF EXISTS decisions');
    }
};
P12B_FILE_EOF
echo "Wrote database/migrations/2026_12_03_000006_create_decisions_table.php"
cat > db/payments.sql <<'P12B_FILE_EOF'
-- P12b: the payments database - a second database, standing in for the system that holds the guests'
-- money. bin/payments.sh setup runs this once (and the payments service in docker-compose.yml, on its
-- first start). The amounts are in euros.

-- What each guest has. Nobody may spend money they do not have.
CREATE TABLE accounts (
    guest_email text          PRIMARY KEY,
    balance     numeric(10,2) NOT NULL CHECK (balance >= 0)
);

-- The deposits taken. One per reservation: a second one for R101 is refused.
CREATE TABLE payments (
    reservation_id text          PRIMARY KEY,
    guest_email    text          NOT NULL,
    amount         numeric(10,2) NOT NULL CHECK (amount > 0)
);

INSERT INTO accounts (guest_email, balance) VALUES
    ('maya@example.com', 500),
    ('omar@example.com', 500),
    ('nora@example.com', 500),
    ('ali@example.com', 100);

-- P10's tools/burst.php books as guest1R7@example.com ... guest15R8@example.com. They get accounts too,
-- so it still books.
INSERT INTO accounts (guest_email, balance)
SELECT format('guest%s%s@example.com', night, room), 500
FROM generate_series(1, 15) AS night, unnest(ARRAY['R7', 'R8']) AS room;
P12B_FILE_EOF
echo "Wrote db/payments.sql"
cat > docs/adr-007-two-phase-commit.md <<'P12B_FILE_EOF'
# ADR-007: a booking and its deposit commit together, with two-phase commit

## Status
Accepted (P12b)

## Context
From P12b a booking takes a deposit of 120 EUR a night from the guest's account. The accounts are in a
second database - the payments database, `hotel_payments` - which commits on its own. Committing the two
one after the other leaves a moment in which half the job is done: in Step 2 a crash in that moment left
booking R901 with no payment (docs/two-databases.md), and nothing anywhere recorded that the two belonged
together.

## Decision
- The app is the coordinator: `App\Api\Commit\TwoPhaseCommit`, called by the unit of work in
  HotelApiController. Every booking request runs in an open hotel transaction; the payments transaction
  is opened by `PostgresPaymentService` on the first deposit.
- A booking that took a deposit is committed with two-phase commit, in this order:
  1. `PREPARE TRANSACTION 'booking-R<n>'` on the hotel database, then `'payment-R<n>'` on payments;
  2. the decision - a row in the `decisions` table - written and committed on the coordinator's own
     connection (`hotel_commits`) before anybody is told;
  3. `COMMIT PREPARED` on both, on the coordinator's own connections (`hotel_commits`, `payments_commits`).
- A no from either side - a declined deposit, a payments database that does not answer, a PREPARE that
  fails - means abort: everything that was asked is rolled back, nothing is booked, and the guest gets 402
  (DepositDeclined) or 503 (NotBooked). A participant that PostgreSQL itself answered "no" is not told to
  undo the name: it made no promise, and the name may be another job's.
- Once the decision is written, nothing is undone. A COMMIT PREPARED that fails is logged "Not finished"
  and finished later by hand - never rolled back - and the guest is still told 201.
- A request that took no deposit (a cancel, a retry answered from its Idempotency-Key) commits on the
  hotel database alone.
- `max_prepared_transactions` is 10 on the hotel PostgreSQL and on its replica (`bin/payments.sh setup`,
  `bin/replica.sh start`; in docker-compose.yml on db, the replica and payments).
- The deposit is not given back when a guest cancels.

## Consequences
- No booking without its payment and no payment without its booking, through a crash (Step 5).
- Every booking writes to disk five times instead of two: about 1 ms more at the median on one machine
  (docs/two-phase-cost.md), and a network round trip more per write if the databases were apart.
- The locks are held for the whole exchange: while a booking is prepared, nobody can book that room for
  those nights and nobody can spend that guest's money.
- If the app dies between the phases, those rows stay locked - with no error - until somebody finishes
  them from the decisions table. With P09's row lock another guest gets 503 Busy every 5 s (lock_timeout);
  with `HOTEL_CONCURRENCY=atomic` his INSERT waits with no timeout at all. There is no automatic recovery:
  somebody has to watch `pg_prepared_xacts` (`bash bin/payments.sh prepared`) and finish every promise the
  decisions table decides.
- Every booking now runs in one transaction from the pre-check to the commit, also without an
  Idempotency-Key: P11's "no header = exactly P10" no longer holds.
- The confirmation email is queued before the commit, so a booking aborted at its last step can still have
  sent one. P12c's outbox fixes that.
- It works only because both databases are ours. A card company's system does not speak
  `PREPARE TRANSACTION`; for that, the answer is a saga (L06.4, P12c).

## Rejected
- One after the other: the half-finished booking of Step 2.
- One database for both - the deposit as a table beside the reservations: the cheapest correct answer, and
  the right one if the hotel could keep the money in its own database. Here the payments database stands
  for a separate system.
- A saga - commit each step, and undo by compensation when a later one fails: no locks held across two
  systems, but the half-finished states are visible to others, and an undo can itself fail. L06.4, P12c.
- Laravel's `DB::transaction()` on each connection, nested: it commits them one after the other - Step 2's
  half-finished booking with nicer syntax.
P12B_FILE_EOF
echo "Wrote docs/adr-007-two-phase-commit.md"
cat > docs/two-databases.md <<'P12B_FILE_EOF'
# Two databases, one booking

The hotel database is `hotel_booking`; the payments database is `hotel_payments` (db/payments.sql), a
second database on the same PostgreSQL that commits on its own. Terminal 2 is `bash bin/payments.sh hotel`,
Terminal 3 is `bash bin/payments.sh psql`.

Laravel's reservations table has no text id: R901 is the row with id 801 (`'R' || (100 + id)`), and a
booking names its guest and room by id.

## One after the other (Step 2)

Omar books R8 for the night of 24 December: booking R901 and a deposit of 120 EUR.

```sql
-- Terminal 2 (hotel)
BEGIN;
INSERT INTO reservations (id, guest_id, room_id, check_in, check_out, status)
VALUES (801, (SELECT id FROM guests WHERE email = 'omar@example.com'), (SELECT id FROM rooms WHERE number = 'R8'),
        '2026-12-24', '2026-12-25', 'Confirmed');
-- Terminal 3 (payments)
BEGIN;
UPDATE accounts SET balance = balance - 120 WHERE guest_email = 'omar@example.com' AND balance >= 120;
INSERT INTO payments VALUES ('R901', 'omar@example.com', 120);
-- Terminal 2
COMMIT;
-- Terminal 3: the app dies before its COMMIT
\q
```

| Moment | Hotel database | Payments database |
|--------|----------------|-------------------|
| Both pieces of work done | R901 written, not committed | 120 taken from Omar, payment written, not committed |
| The hotel database commits | R901 committed: everybody can see it | still not committed |
| The app dies before the second COMMIT | R901 Confirmed | the transaction is rolled back: no payment, Omar still has 500.00 |

A booking with no payment. Nothing anywhere records that the two belonged together, so nothing will ever
finish the second half. The only repair is by hand - `DELETE FROM reservations WHERE id = 801` - and only
if somebody notices.

## Promises first (Step 2)

The same booking, R902 (id 802), with `PREPARE TRANSACTION 'booking-R902'` and `'payment-R902'` instead
of `COMMIT`; then both psql sessions quit and open again.

| Moment | Hotel database | Payments database |
|--------|----------------|-------------------|
| Both prepared | booking-R902: nobody can see it (`r902_visible = 0`) | payment-R902: Omar still shows 500.00 |
| Both psql sessions closed | still prepared | still prepared |
| Decision written | decisions: R902 commit | - |
| COMMIT PREPARED on both | R902 Confirmed | 120.00 taken, Omar has 380.00 |

The promises outlived the sessions that made them. Whoever comes back - you, or a restarted coordinator -
can finish the job, because each side is still holding its half.

## The coordinator in the app (Step 3)

| Request | Answer | Hotel database | Payments database |
|---------|--------|----------------|-------------------|
| nora-r8.json | 201 R101 | R101, decisions: R101 commit | 240.00 taken, Nora has 260.00 |
| ali-r7.json | 402 DepositDeclined | nothing | nothing - Ali still has 100.00 |
| maya-r8.json, `bash bin/payments.sh stop` | 503 NotBooked, in 0.05 s | nothing | not answering |
| maya-r8.json, after `bash bin/payments.sh start` | 201 R104 | R104, decisions: R104 commit | 240.00 taken, Maya has 260.00 |

The ids jump from R101 to R104: the 402 and the 503 took ids from the sequence and were rolled back. A
sequence never gives a number back. Nothing is left prepared: `bash bin/payments.sh prepared` is empty.

## The coordinator killed between the phases (Step 5)

`HOTEL_CRASH_BETWEEN_PHASES=1 php artisan serve --port=5080 --no-reload` (artisan serve passes a shell
variable to its server only with `--no-reload`). Maya booked R7 for 12-14 November:

- curl: `(52) Empty reply from server` - the app stopped the way a crash does (SIGKILL), and `artisan serve` with it.
- The app's last line: `HOTEL_CRASH_BETWEEN_PHASES: booking-R106 and payment-R106 are prepared and the decision is written; stopping before either database is told.`
- `pg_prepared_xacts`: booking-R106 in hotel_booking, payment-R106 in hotel_payments. Maya's balance still showed 260.00.
- The decisions table: R106 commit.

The app was started normally, and Omar booked R7 for 13-15 November. The 13th is one of Maya's nights.

| What | What we saw |
|------|-------------|
| Who waits | Omar's `select * from "rooms" where "id" = $1 ... for update` - `Lock`, `transactionid`, blocked by `{0}`: no process at all, a promise |
| The locks with no pid, hotel database | RowShareLock on rooms (the row P09's lock strategy locked) and guests, RowExclusiveLock on reservations and its sequence, the overlap index, the transaction id |
| The locks with no pid, payments database | RowExclusiveLock on accounts, accounts_pkey and payments, the transaction id |
| Omar's answer | **503 Busy in 5.3 s**: P09's `lock_timeout = '5s'` gave up on the room's row. Every retry got the same until the promise was finished |
| With `HOTEL_CONCURRENCY=atomic` | no row lock and no timeout: Omar's INSERT waited on the overlap rule with no end, as in the sheet (`curl --max-time 8`: `000`) |

How it was finished: the decisions table said **R106: commit**, so

```sql
COMMIT PREPARED 'booking-R106';   -- Terminal 2
COMMIT PREPARED 'payment-R106';   -- Terminal 3
```

Omar's next try answered **409 Unavailable**: R7 for those nights is Maya's. Maya has 20.00, Omar still
500.00 (his deposit was never committed), and `pg_prepared_xacts` is empty.

| The decisions table says | On both databases | Why |
|---|---|---|
| commit | COMMIT PREPARED | The app decided before it died. A database may already have been told; finishing the other way would split the job. |
| nothing for that reservation | ROLLBACK PREPARED | The decision is always written first, so nobody can have been told to commit. |
| abort | ROLLBACK PREPARED | The app decided to undo it. |
P12B_FILE_EOF
echo "Wrote docs/two-databases.md"
cat > docs/two-phase-cost.md <<'P12B_FILE_EOF'
# What two-phase commit costs

Measured with `php tools/commit_cost.php`: the same job - one row in each database - 200 times each way,
after 20 to warm up. Both databases on one PostgreSQL 16, on the Linux test machine. Re-run it on your
laptop and replace the three rows: yours will differ, the ratio will not move much.

| Run | One after the other (median) | Two-phase commit (median) | Two-phase adds |
|-----|------------------------------|---------------------------|----------------|
| 1   | 1.0 ms                       | 2.0 ms                    | 1.1 ms         |
| 2   | 0.8 ms                       | 1.7 ms                    | 0.8 ms         |
| 3   | 0.8 ms                       | 1.8 ms                    | 0.9 ms         |

Why about twice as long: one after the other writes to disk twice (two commits). Two-phase commit writes
five times - two PREPAREs, the decision row, two COMMIT PREPAREDs - and each waits for its own disk.

What the number does not show: for the whole two-phase exchange the room and the guest's money are
locked, not for a moment at the end. With the two databases in different cities, every one of those five
writes would also wait for the network.
P12B_FILE_EOF
echo "Wrote docs/two-phase-cost.md"
cat > tests/Feature/DepositTest.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Payments\Internal\InMemoryPaymentService;
use App\Hotel\Payments\PaymentService;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Tests\TestCase;

/** P12b: a booking takes 120 EUR a night from the guest's account, or is not made. */
final class DepositTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    private InMemoryPaymentService $payments;

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
        $this->payments = new InMemoryPaymentService();
        $this->app->instance(PaymentService::class, $this->payments);
    }

    public function test_a_booking_takes_the_deposit(): void
    {
        $booked = $this->postJson('/reservations', self::MAYA); // R7, 12-14 November: two nights

        $booked->assertCreated()->assertJsonPath('id', 'R101');
        $this->assertSame(['R101' => 24000], $this->payments->taken);
        $this->assertSame(26000, $this->payments->balances['maya@example.com'], '500 - 240');
    }

    public function test_a_declined_deposit_books_nothing(): void
    {
        // Ali has 100 EUR in his account; two nights cost 240.
        $refused = $this->postJson('/reservations', ['guestName' => 'Ali', 'guestEmail' => 'ali@example.com'] + self::MAYA);

        $refused->assertStatus(402)->assertExactJson([
            'title' => 'DepositDeclined', 'status' => 402, 'detail' => 'The deposit for this stay could not be taken.',
        ]);
        $this->assertSame(0, Reservation::query()->count(), 'no booking was saved');
        $this->assertSame(10000, $this->payments->balances['ali@example.com'], 'and no money was taken');
    }
}
P12B_FILE_EOF
echo "Wrote tests/Feature/DepositTest.php"
cat > tests/Feature/TwoPhaseCommitPostgresTest.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;
use Throwable;

/**
 * P12b: the real thing - the hotel test database and the payments test database (hotel_payments_test,
 * made by bin/payments.sh setup), with PREPARE TRANSACTION, the decisions table and COMMIT PREPARED.
 * Skipped when that database is missing or the server allows no prepared transactions.
 */
final class TwoPhaseCommitPostgresTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    protected function setUp(): void
    {
        parent::setUp();

        try {
            $allowed = (int) DB::connection('payments')->scalar('SHOW max_prepared_transactions');
        } catch (Throwable $error) {
            $this->markTestSkipped('No payments test database (bash bin/payments.sh setup): ' . strtok($error->getMessage(), "\n"));
        }

        if ($allowed === 0) {
            $this->markTestSkipped('max_prepared_transactions is 0: run bash bin/payments.sh setup.');
        }

        // The accounts as db/payments.sql opens them, and no payments.
        DB::connection('payments')->unprepared(<<<'SQL'
            TRUNCATE payments;
            UPDATE accounts SET balance = CASE guest_email WHEN 'ali@example.com' THEN 100 ELSE 500 END;
            SQL);
        config(['hotel.payments' => 'postgres']);
        $this->app->forgetInstance(PaymentService::class);

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
    }

    protected function tearDown(): void
    {
        // A promise left behind would hold its rows, and the next test's TRUNCATE would wait for it forever.
        foreach (DB::connection('payments_commits')->select('SELECT gid FROM pg_prepared_xacts') as $left) {
            DB::connection('payments_commits')->unprepared("ROLLBACK PREPARED '{$left->gid}'");
        }

        parent::tearDown();
    }

    public function test_a_booking_and_its_deposit_commit_on_both_databases(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated()->assertJsonPath('id', 'R101');

        $this->assertSame(1, Reservation::query()->count());
        $this->assertSame([['R101', 'commit']], $this->decisions());
        $this->assertSame('260.00', $this->balance('maya@example.com'));
        $this->assertSame(['R101'], DB::connection('payments')->table('payments')->pluck('reservation_id')->all());
        $this->assertSame(0, $this->stillPrepared());
    }

    public function test_a_guest_who_cannot_pay_books_nothing_anywhere(): void
    {
        $this->postJson('/reservations', ['guestName' => 'Ali', 'guestEmail' => 'ali@example.com'] + self::MAYA)
            ->assertStatus(402)->assertJsonPath('title', 'DepositDeclined');

        $this->assertSame(0, Reservation::query()->count());
        $this->assertSame([], $this->decisions(), 'nothing to decide: nothing was prepared');
        $this->assertSame('100.00', $this->balance('ali@example.com'));
        $this->assertSame(0, $this->stillPrepared());
    }

    public function test_a_stopped_payments_database_books_nothing(): void
    {
        config(['database.connections.payments.port' => '1']); // nothing listens there: a stopped database
        DB::purge('payments');

        $this->postJson('/reservations', self::MAYA)->assertStatus(503)->assertJsonPath('title', 'NotBooked');

        $this->assertSame(0, Reservation::query()->count());
        $this->assertSame([], $this->decisions());
    }

    public function test_a_database_that_cannot_promise_aborts_both_and_leaves_another_jobs_promise_alone(): void
    {
        // Another job already holds the name booking-R101 on the hotel database: PREPARE answers 42710.
        DB::connection('hotel_commits')->unprepared("BEGIN; PREPARE TRANSACTION 'booking-R101'");

        try {
            $this->postJson('/reservations', self::MAYA)->assertStatus(503)->assertJsonPath('title', 'NotBooked');

            $this->assertSame(0, Reservation::query()->count(), 'the booking was rolled back');
            $this->assertSame([['R101', 'abort']], $this->decisions());
            $this->assertSame('500.00', $this->balance('maya@example.com'), 'the payments side was never asked, and rolled back');
            $this->assertSame(['booking-R101'], DB::connection('hotel_commits')->table('pg_prepared_xacts')->pluck('gid')->all(),
                'the other job\'s promise is still there: a database that said no out loud is not told to undo the name');
        } finally {
            DB::connection('hotel_commits')->unprepared("ROLLBACK PREPARED 'booking-R101'");
        }
    }

    /** @return list<array{0: string, 1: string}> */
    private function decisions(): array
    {
        return DB::table('decisions')->orderBy('reservation_id')->get()
            ->map(fn ($row): array => [$row->reservation_id, $row->decision])->all();
    }

    private function balance(string $email): string
    {
        return (string) DB::connection('payments')->table('accounts')->where('guest_email', $email)->value('balance');
    }

    private function stillPrepared(): int
    {
        return (int) DB::connection('payments_commits')->scalar('SELECT count(*) FROM pg_prepared_xacts');
    }
}
P12B_FILE_EOF
echo "Wrote tests/Feature/TwoPhaseCommitPostgresTest.php"
cat > tests/Unit/TwoPhaseCommitTest.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Api\Commit\DecisionLog;
use App\Api\Commit\Outcome;
use App\Api\Commit\Participant;
use App\Api\Commit\TwoPhaseCommit;
use PHPUnit\Framework\TestCase;

/**
 * P12b: the coordinator with databases that only write down what they were asked, in the SQL a real one
 * would run. The event lists are the lecture's protocol, in order.
 */
final class TwoPhaseCommitTest extends TestCase
{
    /** @var list<string> */
    private array $events = [];

    public function test_the_decision_is_written_before_anybody_is_told_to_commit(): void
    {
        $outcome = $this->coordinator()->commit('R101', [$this->database('booking'), $this->database('payment')]);

        $this->assertSame(Outcome::Committed, $outcome);
        $this->assertSame([
            "PREPARE TRANSACTION 'booking-R101'",
            "PREPARE TRANSACTION 'payment-R101'",
            'decisions: R101 commit',
            "COMMIT PREPARED 'booking-R101'",
            "COMMIT PREPARED 'payment-R101'",
        ], $this->events);
    }

    public function test_a_no_from_payments_undoes_the_promise_of_bookings(): void
    {
        $outcome = $this->coordinator()->commit('R101', [$this->database('booking'), $this->database('payment', votesYes: false)]);

        $this->assertSame(Outcome::Aborted, $outcome);
        // The payments database is told to undo too: its promise may have landed even if its answer did
        // not. Nobody is ever told to commit.
        $this->assertSame([
            "PREPARE TRANSACTION 'booking-R101'",
            "PREPARE TRANSACTION 'payment-R101'",
            'decisions: R101 abort',
            "ROLLBACK PREPARED 'booking-R101'",
            "ROLLBACK PREPARED 'payment-R101'",
        ], $this->events);
    }

    public function test_a_commit_that_fails_after_the_decision_is_never_undone(): void
    {
        $said = [];
        $coordinator = new TwoPhaseCommit($this->log(), null, function (string $line) use (&$said): void {
            $said[] = $line;
        });

        $outcome = $coordinator->commit('R101', [$this->database('booking', commits: false), $this->database('payment')]);

        $this->assertSame(Outcome::Committed, $outcome, 'the decision is commit: the guest is told 201');
        $this->assertNotContains("ROLLBACK PREPARED 'booking-R101'", $this->events);
        $this->assertContains("COMMIT PREPARED 'payment-R101'", $this->events, 'the other one is still finished');
        $this->assertStringContainsString("Not finished: COMMIT PREPARED 'booking-R101'", $said[0]);
    }

    private function coordinator(): TwoPhaseCommit
    {
        return new TwoPhaseCommit($this->log(), null, static function (string $line): void {
        });
    }

    private function log(): DecisionLog
    {
        return new class($this->events) implements DecisionLog
        {
            /** @param  list<string>  $events */
            public function __construct(private array &$events)
            {
            }

            public function write(string $job, string $decision): bool
            {
                $this->events[] = "decisions: {$job} {$decision}";

                return true;
            }
        };
    }

    /** A participant that records each message, and votes and commits as told. */
    private function database(string $name, bool $votesYes = true, bool $commits = true): Participant
    {
        return new class($name, $this->events, $votesYes, $commits) implements Participant
        {
            /** @param  list<string>  $events */
            public function __construct(private readonly string $name, private array &$events, private readonly bool $votesYes, private readonly bool $commits)
            {
            }

            public function name(): string
            {
                return $this->name;
            }

            public function prepare(string $gid): bool
            {
                $this->events[] = "PREPARE TRANSACTION '{$gid}'";

                return $this->votesYes;
            }

            public function commitPrepared(string $gid): bool
            {
                $this->events[] = "COMMIT PREPARED '{$gid}'";

                return $this->commits;
            }

            public function rollbackPrepared(string $gid): void
            {
                $this->events[] = "ROLLBACK PREPARED '{$gid}'";
            }
        };
    }
}
P12B_FILE_EOF
echo "Wrote tests/Unit/TwoPhaseCommitTest.php"
cat > tools/commit_cost.php <<'P12B_FILE_EOF'
<?php

declare(strict_types=1);

/*
 * P12b Step 4: what two-phase commit costs on your laptop.
 *
 * The same small job - one row in the hotel database, one row in the payments database - done 200 times
 * each way, on scratch tables of its own:
 *
 *   one after the other   INSERT, COMMIT in the hotel database; then INSERT, COMMIT in payments
 *   two-phase commit      INSERT in both; PREPARE TRANSACTION in both; the decision row;
 *                         COMMIT PREPARED in both
 *
 * The two ways take turns, so a laptop that slows down halfway slows both alike. The first 20 of each are
 * a warm-up and are not counted. The scratch tables are dropped at the end; the hotel's own tables are
 * never touched. The databases come from .env (DB_* and HOTEL_PAYMENTS_*), as the app's do.
 *
 *   php tools/commit_cost.php
 */

const ROUNDS = 200;
const WARM_UP = 20;

function env_value(string $name, string $default): string
{
    $value = getenv($name);
    if ($value !== false && $value !== '') {
        return $value;
    }
    $lines = @file(__DIR__ . '/../.env', FILE_IGNORE_NEW_LINES) ?: [];
    foreach (array_reverse($lines) as $line) {
        if (str_starts_with($line, $name . '=')) {
            $found = trim(substr($line, strlen($name) + 1), "\"' ");
            return $found === '' ? $default : $found;
        }
    }
    return $default;
}

function connect(string $host, string $port, string $database): PDO
{
    // Autocommit: every statement goes to the server as written, BEGIN and COMMIT included, so what is
    // timed is exactly the SQL below and nothing the driver adds.
    return new PDO("pgsql:host={$host};port={$port};dbname={$database}", env_value('DB_USERNAME', 'postgres'),
        env_value('DB_PASSWORD', ''), [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
}

function one_after_the_other(PDO $hotel, PDO $payments, int $job): void
{
    $hotel->exec('BEGIN');
    $hotel->exec("INSERT INTO cost_bookings VALUES ({$job})");
    $hotel->exec('COMMIT');
    $payments->exec('BEGIN');
    $payments->exec("INSERT INTO cost_payments VALUES ({$job})");
    $payments->exec('COMMIT');
}

function two_phase(PDO $hotel, PDO $payments, int $job): void
{
    $hotel->exec('BEGIN');
    $hotel->exec("INSERT INTO cost_bookings VALUES ({$job})");
    $hotel->exec("PREPARE TRANSACTION 'cost-booking-{$job}'");
    $payments->exec('BEGIN');
    $payments->exec("INSERT INTO cost_payments VALUES ({$job})");
    $payments->exec("PREPARE TRANSACTION 'cost-payment-{$job}'");
    $hotel->exec("INSERT INTO cost_decisions VALUES ({$job}, 'commit')");
    $hotel->exec("COMMIT PREPARED 'cost-booking-{$job}'");
    $payments->exec("COMMIT PREPARED 'cost-payment-{$job}'");
}

function forget_old_runs(PDO $connection): void
{
    // A run that was stopped halfway can leave a promise behind, and a promise holds its table: the DROP
    // TABLE below would wait for it forever. Undo any the last run left.
    foreach ($connection->query("SELECT gid FROM pg_prepared_xacts WHERE gid LIKE 'cost-%' AND database = current_database()") as $row) {
        $connection->exec("ROLLBACK PREPARED '{$row['gid']}'");
    }
}

/** The median and the 95th percentile: the time 190 of the 200 jobs stayed under. @param list<float> $ms */
function summary(array $ms): array
{
    sort($ms);
    $middle = intdiv(count($ms), 2);
    return [($ms[$middle - 1] + $ms[$middle]) / 2, $ms[(int) (count($ms) * 0.95) - 1]];
}

$host = env_value('DB_HOST', '127.0.0.1');
$hotel = connect($host, env_value('DB_PORT', '5432'), env_value('DB_DATABASE', 'hotel_booking'));
$payments = connect(env_value('HOTEL_PAYMENTS_HOST', $host), env_value('HOTEL_PAYMENTS_PORT', env_value('DB_PORT', '5432')),
    env_value('HOTEL_PAYMENTS_DATABASE', 'hotel_payments'));
forget_old_runs($hotel);
forget_old_runs($payments);
$hotel->exec('DROP TABLE IF EXISTS cost_bookings, cost_decisions');
$hotel->exec('CREATE TABLE cost_bookings (id int PRIMARY KEY)');
$hotel->exec('CREATE TABLE cost_decisions (id int PRIMARY KEY, decision text NOT NULL)');
$payments->exec('DROP TABLE IF EXISTS cost_payments');
$payments->exec('CREATE TABLE cost_payments (id int PRIMARY KEY)');

$ways = ['one after the other' => 'one_after_the_other', 'two-phase commit' => 'two_phase'];
$timings = ['one after the other' => [], 'two-phase commit' => []];
$job = 0;
for ($turn = 0; $turn < WARM_UP + ROUNDS; $turn++) {
    foreach ($ways as $name => $run) {
        $job++;
        $started = hrtime(true);
        $run($hotel, $payments, $job);
        if ($turn >= WARM_UP) {
            $timings[$name][] = (hrtime(true) - $started) / 1e6;
        }
    }
}

$hotel->exec('DROP TABLE cost_bookings, cost_decisions');
$payments->exec('DROP TABLE cost_payments');

printf("Booking and deposit, %d times each way, after %d to warm up:\n", ROUNDS, WARM_UP);
$medians = [];
foreach ($timings as $name => $ms) {
    [$median, $slow] = summary($ms);
    $medians[$name] = $median;
    printf("  %-20s  median %.1f ms   95th percentile %.1f ms\n", $name, $median, $slow);
}
printf("Two-phase commit adds %.1f ms to the median booking.\n", $medians['two-phase commit'] - $medians['one after the other']);
P12B_FILE_EOF
echo "Wrote tools/commit_cost.php"
cat >> docs/design-notes.md <<'P12B_FILE_EOF'

# P12b design notes

## Before
- One database holds everything a booking writes. The Payments module exists (P05) but a booking never calls it.

## Step 1 · The payments database, the Laravel/Mac way
- No Docker: `bash bin/payments.sh setup` sets `max_prepared_transactions = 10` (ALTER SYSTEM, then one restart
  of PostgreSQL - `brew services restart` - with the replica stopped and started around it, because a replica must
  allow at least as many), and creates `hotel_payments` and `hotel_payments_test` from `db/payments.sql`.
- It is a second database on the same server, not a second server: it has its own tables and its own
  transactions, which is all two-phase commit needs. docker-compose.yml has the sheet's `payments` service too
  (host port 5435, because 5434 is P12's replica).
- The decisions table is a migration in the hotel database (`php artisan migrate`).

## Step 3 · The coordinator in the app
- `PaymentService::takeDeposit($reservationId, $guestEmail, $amountCents)`, PaymentStatus gains Unavailable.
  `PostgresPaymentService` (conditional UPDATE of the account, then the payment row), `InMemoryPaymentService`
  (the deposit tests), `SimulatedPaymentService` (the tests written before P12b: `HOTEL_PAYMENTS=simulated`).
- BookingService takes 120 EUR a night (`DEPOSIT_PER_NIGHT_CENTS`, `DateRange::nights()`). The sheet takes it
  before the save; Laravel's code R101 comes from the INSERT, so it is taken right after it, and a booking whose
  deposit was not paid is discarded (`ReservationStore::discard`) - in memory too.
- `App\Api\Commit`: TwoPhaseCommit, Participant, PostgresParticipant, DecisionLog, PostgresDecisionLog, Outcome.
  After `PREPARE TRANSACTION` the session has no transaction, but Laravel still counts one: `rollBack(0)` only resets
  its count, because PDO sees nothing to roll back.
- The unit of work (`HotelApiController::inUnitOfWork`): not 2xx → roll back both; 2xx and the payments connection
  has no open transaction → commit the hotel database alone; otherwise two-phase commit named after the answer's id.
- A failed connect is a bare PDOException whose code is the driver's (7), not the SQLSTATE: the payment service reads
  `SQLSTATE[08006]` from the message to know the database is unreachable.
- `bash bin/payments.sh stop|start`: the payments database shares the server, so "stop" is
  `ALLOW_CONNECTIONS false` plus ending its sessions - to the app the same connection failure (SQLSTATE 08006).

## Step 5 · Kill the coordinator
- `HOTEL_CRASH_BETWEEN_PHASES=1` kills the PHP process with SIGKILL after the decision is written. Only with
  `php artisan serve --no-reload`: without it artisan serve does not pass shell variables to its server.
- Laravel difference: P09's row lock strategy has `lock_timeout = '5s'`, so the guest who meets a stuck promise gets
  503 Busy every 5 s instead of waiting forever; with `HOTEL_CONCURRENCY=atomic` he waits with no end, as in the sheet.
- pg_locks and pg_prepared_xacts are per server: both databases' promises are listed together, with a database column.

## After
- Tests: 93 green (84 + 3 coordinator tests with recording databases + 2 deposit tests with the in-memory payments
  + 4 real two-phase commits against `hotel_payments_test`, skipped when it is missing).
- openapi.yaml 1.6.0 (1.5.0 was P12): 402 DepositDeclined, 503 NotBooked.
- Decision: docs/adr-007-two-phase-commit.md. Measured: docs/two-phase-cost.md. Traced: docs/two-databases.md.
P12B_FILE_EOF
echo "Added the P12b section to docs/design-notes.md"
chmod +x bin/payments.sh bin/replica.sh

echo
echo "P12b is in place. Next:"
echo "  bash bin/payments.sh setup   # max_prepared_transactions = 10 (restarts PostgreSQL once), hotel_payments"
echo "  php artisan migrate          # the decisions table"
echo "  php artisan test             # 93 tests"
