# Hotel booking

A hotel booking API built around one hard rule: **one room never has two guests on the same night**, even when two people press "Book" at the same moment.

PHP 8.3 · Laravel 13 · PostgreSQL · Redis · PHPUnit · OpenAPI

## What it shows

- **No double booking**: row locks in the application and an exclusion constraint in PostgreSQL as the last line of defence, tested with real two-process races
- **Safe retries**: an `Idempotency-Key` is claimed in the same transaction as the booking
- **Reliable messages**: confirmations go through a transactional outbox, a relay and a broker
- **Payments as a saga**: hold, charge, confirm, and a refund when a later step fails
- **Fast reads**: cache-aside search in Redis and a PostgreSQL read replica with read-your-writes
- **Modular monolith**: four modules with tested borders, and an architecture decision record for each big choice

```mermaid
flowchart LR
  G[Guest] -->|POST /reservations| A[Laravel API]
  G -->|GET /rooms/availability| A
  A <-->|search cache| R[(Redis)]
  A -->|booking + outbox row, one transaction| P[(PostgreSQL)]
  P -->|replication| Q[(Read replica)]
  A -->|hold, charge, refund| C[Card company]
  P --> O[Outbox relay] --> B[[Broker]] --> E[Email service]
```

## How it grew

This is the course project of the software design practices P03–P14, extended one practice at a time.
Requirements are mapped onto Laravel in `docs/design-notes.md`.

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
| P12c | The confirmation as an outbox row (relay, broker, email service), the booking as a saga with a card company (hold, charge, confirm; refund; in-tray), version vectors on the special request | `bin/broker.sh`, `php artisan hotel:outbox`, `php artisan hotel:recover`, `docs/outbox-trace.md`, `docs/saga-trace.md`, `docs/clash-report.md`, `docs/adr-008-sagas-and-one-database.md` |
| P13 | Which part deserves its own service: inventory, call vs event failures, scorecard - no code change | `docs/service-boundaries.md`, `docs/scorecard.md`, `docs/adr-009-notifications-service.md` |
| P14 | Notifications as a clean module: outbox code moved to Reservations, `notifications.emails` in its own schema, a table-ownership test | `docs/clean-module.md`, `db/move-emails.sql`, `tests/Unit/TableOwnershipTest.php` |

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
bash bin/broker.sh start|stop|ping|notes   # P12c: the message broker, a second Redis on port 6381
php artisan hotel:outbox         # P12c: the relay and the email service - delivers every confirmation note
php artisan hotel:recover        # P12c: carries on every unfinished booking (run it before serve)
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
| `HOTEL_PAYMENTS` | `postgres` | the card company: `postgres` (its database, hotel_payments), `memory`, `simulated` (always charged; the tests) |
| `HOTEL_PAYMENTS_DATABASE` | `hotel_payments` | the payments database (`HOTEL_PAYMENTS_HOST`/`_PORT` default to `DB_HOST`/`DB_PORT`) |
| `HOTEL_NOTIFICATIONS` | `outbox` | `outbox`: the note in the booking's transaction, delivered by `hotel:outbox` (P12c); `queue`: P10's queue |
| `HOTEL_BROKER_PORT` | `6381` | the broker Redis (P12c) |
| `HOTEL_CRASH_AFTER_CHARGE` / `HOTEL_CRASH_BEFORE_MARK` | off | `1` stops the server after the charge / `hotel:outbox` after publishing (P12c Steps 4 and 2) |

Whatever the strategy, the database constraint `reservations_no_double_booking` keeps the rule
(ADR-003); a refused booking answers 409 Unavailable, a room too busy to decide answers 503 Busy.

## Layout

```text
app/Hotel/{Rooms,Reservations,Payments,Notifications}/   the four modules; Internal/ is private
app/Broker/                                               the broker client both sides share (P14)
app/Providers/HotelServiceProvider.php                    the wiring: picks the Internal classes
app/Http/, app/Api/, routes/api.php                       the HTTP API, the cache and /stats
app/Console/                                              demo, race, show and the notification worker
database/migrations/                                      tables and the exclusion constraint
docs/                                                     requirements, design notes, ADRs, diagrams
tools/                                                    measure, race-http, api-check, burst, queue-trace
```

## Author

Mirmakhmud Kamilov · [GitHub](https://github.com/mirmakhmudx) · [LinkedIn](https://www.linkedin.com/in/mirmakhmud-kamilov-a2bb53335)
