# P03 design notes

## Why design before code
Low-level design decides which classes exist (Guest, Room, Reservation, DateRange, ...), what information each class keeps, which methods it has, and which class calls which, before any code is typed. The overlap rule is then written once, in DateRange.overlaps(), so the website and the reception desk can never follow different rules.

## Where the methods live
- Cancel() lives in Reservation: cancelling only changes the reservation's own status (Confirmed -> Cancelled); nothing is deleted.
- HasOverlap() lives in ReservationStore: only the store can see all the reservations of a room.
- Overlaps() lives in DateRange: it needs only the two pairs of dates that DateRange already has.
- Reserve() lives in BookingService: it runs the steps in order (check dates, check overlap, save, email, answer).

## Activity traces
- Omar, R7, 13-15 November (Maya has 12-14): first diamond "check-out after check-in?" -> Yes. Second diamond "a Confirmed booking shares a night?" -> Yes (the night of the 13th). The request ends at "Unavailable - save nothing".
- Nora, R7, 14-16 November: first diamond -> Yes. Second diamond -> No (Maya leaves on the 14th, no shared night). The reservation is saved as Confirmed, the email is sent, the answer is "Accepted R102".
- Omar, R8, 15-15 November: first diamond -> No (check-out is not after check-in). The request ends at "InvalidDates - save nothing".

## Prediction
Nora asks for R7 on 14-16 November: Accepted R102, because Maya checks out on the 14th and the check-out day is free.

## The race
Prediction: R7 will have 2 Confirmed reservations for 12-14 November.
What happened: Maya and Omar both got Accepted (R101 and R102), so R7 has two Confirmed reservations for the same nights and requirement R3 is broken. The problem appears between the two calls in Reserve: HasOverlap() (check) and Save() (act). Both requests checked before either one saved, so both saw an empty room. P09 fixes it in the database.

## Laravel mapping
Paths as of P03. Since P06 these classes live in the four modules under app/Hotel/ (see "Modules" under P06).

| Diagram class | Laravel file |
|---|---|
| DateRange | app/Hotel/Domain/DateRange.php (value object) |
| ReservationStatus | app/Hotel/Domain/ReservationStatus.php (enum) |
| Guest, Room, Reservation | app/Models/*.php (Eloquent) |
| ReservationStore | app/Hotel/Persistence/ReservationStore.php + EloquentReservationStore.php (repository, PostgreSQL) |
| EmailSender | app/Hotel/Notification/EmailSender.php + SimulatedEmailSender.php |
| BookingService, BookingResult | app/Hotel/Booking/ |
| Demo and race | php artisan hotel:demo [--race], php artisan hotel:show R101 |

# P04 design notes

## Refactoring
Refactoring changes how the code is organised, but not what the app does for the guest.
Must stay the same:
- the tests pass after every move,
- the demo prints the same nine lines as in P03,
- the race still double-books (refactoring does not fix bugs; P09 does).

## What our code breaks
- The interface was called EmailSender, but the hotel wants SMS too (O: open/closed). The name promised one way of sending; BookingService should only know "a notification". Renamed to NotificationSender.
- There was no store without a database (D: dependency inversion), so every test needed PostgreSQL and was slow. Added InMemoryReservationStore.
- A sender that throws after the reservation was saved would break Reserve and hide the saved booking from the caller. This is the new rule R6, fixed in Step 7.
- A demo pause sits inside Reserve() on purpose, for the race. It goes in P09.

## Laravel mapping (after P04)
Paths as of P04. Since P06 these classes live in the four modules under app/Hotel/ (see "Modules" under P06).

| Diagram class | Laravel file |
|---|---|
| BookingService | app/Hotel/Booking/BookingService.php |
| IReservationStore | app/Hotel/Persistence/ReservationStore.php |
| InMemoryReservationStore | app/Hotel/Persistence/InMemoryReservationStore.php |
| EloquentReservationStore (PostgreSQL) | app/Hotel/Persistence/EloquentReservationStore.php |
| INotificationSender | app/Hotel/Notification/NotificationSender.php |
| EmailNotificationSender, SmsNotificationSender | app/Hotel/Notification/ |
| FakeNotificationSender (tests only) | tests/Support/FakeNotificationSender.php |
| Composition root | app/Providers/HotelServiceProvider.php |

## Proof
- tests: all pass (the old tests unchanged, plus 8 new tests without a database)
- demo: the same nine lines as in P03
- race: still "Double booking!"

# P06 design notes

## Before

- Tests: 24 green (8 behaviour tests in BookingServiceWithFakesTest, 16 others).
- Demo (php artisan hotel:demo): the nine lines, ending with "Confirmation emails sent: 2".
- Race (php artisan hotel:demo --race): "Double booking!" (P09 fixes it).

## Modules

| Module | Public contract (others may use) | Internal code (only the module, the wiring and the tests) |
|---|---|---|
| Rooms | Room, RoomCatalog | InMemoryRoomCatalog, EloquentRoomCatalog |
| Reservations | BookingService, BookingResult, BookingOutcome, Reservation, Guest, DateRange, ReservationStatus, ReservationStore | InMemoryReservationStore, EloquentReservationStore |
| Payments | PaymentStatus, PaymentService | SimulatedPaymentService |
| Notifications | Confirmation, NotificationSender | EmailNotificationSender, SmsNotificationSender |

The wiring is App\Providers\HotelServiceProvider. App\Hotel\Support (Pause, FiberPause,
FiberScheduler) only serves the race demo and stays outside the modules until P09.

## Architecture rules

1. Reservations uses only the public contracts of other modules: BookingService may use the Notifications contract, never the email sender.
2. Rooms does not depend on any other module.
3. Payments and Notifications do not depend on Reservations: the arrows point one way.
4. Outside the modules, only the wiring (app/Providers) and the console tools (app/Console) may name Internal
   code; app/Http, app/Api, routes and tools use public contracts (tests/Unit/HttpBorderTest.php, added after P09).

## Broken on purpose

Rule 1 failed when BookingService named EmailNotificationSender directly. The message
named app/Hotel/Reservations/BookingService.php and App\Hotel\Notifications\Internal\EmailNotificationSender.
The behaviour tests stayed green: only the architecture test sees a wrong dependency.

## After

- Tests: 27 green (the 24 from before and the 3 architecture checks).
- Demo: the same nine lines as in "Before".
- Race: still "Double booking!" (P09 fixes it).

# P07 design notes

## Why HTTP
The booking rules were only reachable from the command line. HTTP lets a website and the reception desk
use the same rules. The controller only translates: HTTP request -> BookingService call -> HTTP answer.
It never repeats a rule (the overlap rule stays in DateRange, the booking rule in BookingService).

## Outcome -> HTTP status

| BookingService answer | HTTP |
|---|---|
| Accepted | 201 {id, status, notificationFailed} |
| Unavailable | 409 problem Unavailable |
| InvalidDates | 400 problem InvalidDates |
| cancel true / false | 204 / 404 problem NotFound |
| unknown room, bad body, bad limit | 400 problem UnknownRoom / InvalidRequest |

## Laravel mapping (after P07)

| Part | File |
|---|---|
| The three endpoints | app/Http/Controllers/HotelApiController.php |
| Problem details | app/Http/Problem.php |
| Routes (no /api prefix) | routes/api.php, bootstrap/app.php |
| The contract | docs/openapi.yaml (also served at GET /openapi.yaml) |
| Database | docker-compose.yml (PostgreSQL 18, host port 5433); tables from the migrations |

## Rule
The HTTP API uses only public contracts of the modules (tests/Unit/HttpBorderTest.php).

## API decisions
- Room numbers are text, so free rooms come in text order: R10 comes before R7, and "after" compares text too.
- Clients compare the error "title"; "detail" is a sentence for people and may change.
- The room type is catalog data from the rooms table, not a fixed list in the API: a new type needs no API change.

## API tests
- Search: GET /rooms/availability for 12-14 Nov answers 200 with R7 and R8, page by page with limit and after.
- Bad search input: bad dates or a bad limit answer 400 with problem details (application/problem+json).
- Book twice: Maya's POST answers 201 with R101; Omar's POST for a shared night answers 409 Unavailable.
- Bad bodies: a body that is not JSON or misses a field answers 400 InvalidRequest; an unknown room 400 UnknownRoom.
- Cancel twice: DELETE answers 204, then 404 NotFound, and the room is free again.
- Contract: GET /openapi.yaml returns docs/openapi.yaml.

## After (P07)

- Tests: 34 green (the 27 from P06, 1 HTTP border check, 6 API tests).
- Eight requests in docs/api-check.md: 200, 201, 200 (only R8), 409, 400, 400, 204, 404.
- Database for the running app: the local PostgreSQL (database hotel_booking). docker-compose.yml is
  the Docker version of the same database; Docker is not installed on this Mac, so it was not run here.
- Restart check (step 8 of docs/api-check.md): TODO, write the result here after running it.
- Race: still "Double booking!" (P09 fixes it).

# P08 design notes

## Cache rule
Booking never reads the cache. Only the free-room search does; PostgreSQL decides every booking.

## What changed
- app/Api/: KeyValueStore (3 commands), LaravelKeyValueStore, AvailabilityCache, Stats, CountingReservationStore.
- GET /stats: four counters. They live in the cache store, because `php artisan serve` starts a new process per request.
- HOTEL_CACHE=false switches the search cache off, to measure the search without it.
- Redis and Docker were not available on this Mac: the file cache store was used (CACHE_STORE=file).

## After
- Tests: 41 green (the 34 from P07, 4 cache-logic tests, 3 cache API tests).
- Measurements: 2,000 database queries without the cache, 2 with it (docs/cache-experiment.md).
- Stale result seen with the four requests and fixed by the version number.
- Race: still "Double booking!" (P09 fixes it).

## After (P08, measured)
- Without the cache: 1,000 searches = 2,000 database queries, 124.2 ms average, 145.7 ms p95.
- With the cache: 8 database queries, 128.7 ms average, 164.1 ms p95. Fewer queries, not a faster request on this laptop.

# P09 design notes

See docs/p09-protect-the-last-seat.md for the trace, the comparison of the three repairs and the evidence.
Decision: docs/adr-003-booking-concurrency.md (the constraint, the row lock in front of it, the rejected repairs and their costs).

- ReservationStore::placeIfFree() replaces the two calls hasOverlap + save in BookingService::reserve.
- ConcurrencyStrategy: unprotected (v1, kept to show the bug), atomic, optimistic, lock (default).
- The database has the last word: exclusion constraint reservations_no_double_booking.
- Real races: php artisan hotel:race; tests/Feature/ConcurrentBookingTest.php (two processes per pair).

## After (P09)
- Tests: 55 green (203 assertions).
- hotel:race, 100 pairs of real processes: unprotected 100 double bookings, atomic insert 93 (without the constraint),
  optimistic 0, row lock 0; with the constraint on: 0 for all four (docs/p09-protect-the-last-seat.md, section 4b).

## Demos after P09
- `php artisan hotel:demo`: the nine lines, on the list store (in memory). It no longer deletes reservations in PostgreSQL.
- `php artisan hotel:demo --race`: "Only one guest has R7." (it used to say "Double booking!").
  The list store checks and saves with no gap in between: that is its in-process lock.
- `php artisan hotel:demo --race --unprotected`: the version 1 bug, still "Double booking!", in memory only.
- No app command drops the constraint any more: `hotel:race --without-constraint` was removed,
  and `hotel:race` asks before it deletes reservations (`--force` skips the question).
- Tests: 2 more (tests/Feature/HotelDemoCommandTest.php).

## Fixes 3-4-5 after P09
- Every strategy maps the constraint's refusal (23P01) to Unavailable (409). Lock timeout (55P03), deadlock (40P01)
  and an optimistic TooMuchContention answer 503 Busy with Retry-After: 1 (openapi.yaml 1.2.0). Never a 500.
- Tests: 4 more (tests/Feature/RefusedSaveTest.php). Two old tests now expect the clean answer instead of a database error.
- docker-compose.yml: Redis 8 next to PostgreSQL (service cache, P08 Step 2). .env.example matches docker compose
  (pgsql on 5433, CACHE_STORE=redis, REDIS_CLIENT=predis).
- tools/api-check.sh runs the ten requests of docs/api-check.md, restart included, and writes the ✓ marks.

## Fixes 6-12 after P09
- A cache hit answers from the copy alone ("R7:Standard,R8:Deluxe"): no SQL at all. It used to read the rooms table.
  A copy in the old format ("R7,R8") is treated as a miss.
- Border rule 4: only app/Providers and app/Console may name Internal code outside the modules (HttpBorderTest).
- Two first bookings with the same new email at the same moment: no fix needed, Guest::firstOrCreate falls back to
  createOrFirst, which catches the unique violation and reads the row the other request created.
- Docs: doubled sections removed, the interleaving trace has its eight rows, old paths marked, code names updated.
- Tests: 64 green (after fix-1 ... fix-6-12).

## Fixes 13-17 after P09
- README.md: the project's own (practices, start, API, checks), instead of the Laravel default.
- Removed the Laravel example tests and the welcome page; GET / answers a JSON pointer to /openapi.yaml.
- .env.testing.example has no APP_KEY any more: `php artisan key:generate --env=testing` makes one.
- Tests: 62 green (the 64 after fix-6-12, minus the two Laravel example tests).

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

# P11 design notes

## Step 1 · The bug, made real
- `test_the_same_key_twice_makes_one_booking_and_returns_the_same_id` sends Maya's booking with
  `Idempotency-Key: k-7f3a`, ignores the reply, and sends it again. It asserts two equal 201s and one reservation.
- On the P10 code the second request gets **409 Unavailable** - for Maya's own room
  ("Expected response status code [201] but received 409"). Counting rows would have passed: P09's rule already
  guarantees one booking. What was wrong is the answer.

## Steps 2-5 · The Laravel shape
- Step 2: the table is a migration (`2026_11_30_000005_create_idempotency_keys_table.php`), not `db/init.sql`:
  `key text PRIMARY KEY, request_hash text NOT NULL, reservation_id text, created_at timestamptz DEFAULT now()`.
  `reservation_id` holds the code the client was given (R101).
- Step 3: `HotelApiController::inOneTransaction()` is the unit of work for a keyed booking: `DB::beginTransaction()`,
  claim the key, book exactly as P10, write R101 next to the key, then COMMIT on a 2xx and ROLLBACK on anything else.
  Eloquent and `DB::` share one connection, so the key and the booking are in the same transaction.
- The booking strategy now runs in a SAVEPOINT when a transaction is open (Laravel turns a nested
  `DB::transaction()` into one), so a refused INSERT (23P01) does not abort the transaction that holds the key.
- Step 4: in `PostgresIdempotencyStore::claim()` the duplicate-key error **23505** is the signal "seen before":
  roll back to the savepoint, read `request_hash` and `reservation_id`, and answer 201 with that reservation.
  Only 23505 is caught; anything else is a real fault.
- Step 5: a different hash under the same key answers **422 IdempotencyKeyReused** (openapi.yaml 1.4.0: 1.3.0 was
  already taken by P10's /stats counters).
- No header: exactly P10's path, no transaction around it, so `hotel:race`, the demo and every older test are unchanged.
- The hash is md5 of `guestName|guestEmail|room|checkIn|checkOut` (`RequestHash::of`), nothing that changes between attempts.

## Step 6 · Retry without a storm
- `App\Api\Retry::withBackoff()`: ceiling 100 ms doubling to 3200 ms, full jitter (random 0..ceiling), and a deadline
  measured on a monotonic clock started before the first attempt. Test: an operation that always fails stops after
  4 attempts and 700 ms of waiting with a 1000 ms deadline, and after 3 attempts when each attempt takes 300 ms.
- Retry only what may succeed next time (timeout, connection failure, 503). Never 400 or 422.

## After
- Tests: 77 green (69 + 5 API tests, among them two real PHP processes sending the same key at the same moment
  with `HOTEL_SLOW_STEP=0.3`: one booking, two identical 201s + 2 retry tests + 1 key store test).
- Over real HTTP: the same key twice → 201 R101 twice, one row; the same key for R8 → 422; no key → P10's 409.
- Keys live 24 hours: `php artisan hotel:forget-keys`, scheduled daily in `routes/console.php`.
- Decision: docs/adr-005-idempotent-booking.md.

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
- Over real HTTP on the Mac with replay paused: booking R133 → 201 + cookie; without the cookie 404 from the replica;
  with it 200 from the primary; six seconds later 404 from the replica again; after resume 200 from the replica.
- A first try showed the cookie's 5 s in action by accident: copying the next command took longer than 5 s, curl
  dropped the expired cookie, and Maya read the replica. The window is short on purpose.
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

# P12c design notes

If the hotel could keep its own money, the deposit would move inside one database - a table beside the
reservations, committed with the booking - and the saga, its in-tray and its refunds would disappear.

## Step 1 · The confirmation that is never sent
- Laravel's P10 queue lives in Redis, not in the app's memory, so killing `php artisan serve` loses nothing.
  What loses the email is killing the worker (`hotel:notifications`) while it sends: it has already taken the
  confirmation off the list. `HOTEL_NOTIFICATIONS=queue` brings P10's path back to show it.

## Step 2 · The outbox and the relay
- `OutboxNotificationSender` writes the note on the default connection - the booking's own transaction. The
  saga's confirm step calls it with no try: a note that cannot be written fails the step. reserve() (the demo,
  the race tools, the service tests) keeps P10's R6 rule.
- `php artisan hotel:outbox` is the relay and the email service in one loop (artisan serve cannot run a
  background loop). Each has its own database connection and its own broker connection. `--once` for the tests.
- The broker is a Redis Stream on a second Redis: `bash bin/broker.sh start` (port 6381, appendfsync always,
  files in ~/hotel-broker); docker-compose.yml's `broker` service for the Docker version.
- `HOTEL_CRASH_BEFORE_MARK=1 php artisan hotel:outbox` stops after publishing and before marking.

## Step 3 · The booking as a saga
- Payments' contract is `CardCompany` (charge, refund, each with a request id); `PostgresCardCompany` is the given
  card company on the `payments` connection (hotel_payments, `charges` and `accounts.closed` added by
  `bash bin/payments.sh setup`). P12b's PaymentService, the coordinator and their tests are deleted.
- Rooms gains `FrontDesk` (rooms.in_service). Reservations gains Pending, `hold`, `canConfirm`, `confirm`,
  `release`; the overlap constraint and P09's atomic insert count Pending too.
- `App\Api\Saga`: BookingSaga, SagaRun, SagaLog (Postgres / in memory), HotelWork, SagaAnswer. One step = one
  `DB::transaction()`; every step after the first starts with the compare-and-set on saga_runs.
- Reservation codes come from the INSERT (R101), so the charge request id `c-R101` is made in the hold step,
  right after the reservation is saved, and stored in saga_runs before anything is charged.

## Step 4 · When a later step is refused
- `HOTEL_CRASH_AFTER_CHARGE=1 php artisan serve --port=5080 --no-reload` kills the server after the charge.
- "The app starts" = `php artisan hotel:recover && php artisan serve --port=5080`: hotel:recover drives every
  unfinished run on before a single request is taken.

## Step 5 · One counter per machine
- `PUT /reservations/{id}/special-request` with `{"specialRequest": ..., "basedOn": {...}}`; `Versions::compare` and
  `advance` in the Reservations module; the row is read `FOR UPDATE`, so two edits are compared one after the other.
- The body is decoded from the raw content: Laravel's ConvertEmptyStringsToNull would turn "" into null, and an
  empty request must be refused, not stored as a second "nothing". `{}` and `[]` look alike in PHP, so the raw
  JSON decides that basedOn is an object.

## After
- Tests: 107 green - P12b's 9 two-phase commit tests deleted, and added: 3 outbox, 5 saga and 4 version unit
  tests; 4 saga API tests, 3 special-request tests, 3 against the card company's database
  (hotel_payments_test) and 1 end to end through the broker (skipped while it is down).
- openapi.yaml 1.7.0 (1.6.0 was P12b). Decision: docs/adr-008-sagas-and-one-database.md; ADR-007 superseded.

# P13 design notes

No code changed: only docs/ (service-boundaries.md, scorecard.md, adr-009-notifications-service.md,
quality-scenarios.md S7, the draw.io page "Service boundaries").

- The two failures were caused on the running app, not on empty databases: R149 (broker stopped, 201) and
  R150 (card company stopped, 503 DepositUnconfirmed, voided by `hotel:recover`).
- Laravel already runs the relay and the email service in their own process (`hotel:outbox`), so S3 is
  scored 0 for "stay one app": the split buys separate releases (S7), not a separate process.
- Before the notification service can be released alone, both teams must agree on the note: its fields
  (reservation id, guest email, room, dates) and that a field is never renamed or removed without both.

# P14 design notes

## Step 2 · Move, do not rewrite
- `git mv` for every file: the outbox writer and the relay to `app/Hotel/Reservations/Internal/Outbox`, the
  broker client (`RedisStreamBroker`, `Publisher`, `Delivery`) to `app/Broker` (shared), `Note` to the
  Notifications contract, the email service to `app/Hotel/Notifications/Internal/Email`. Only namespaces and
  `use` lines changed; the three P06 architecture checks still pass - Reservations' internal code uses only
  Notifications' public `Note`, `Confirmation` and `NotificationSender`.

## Step 3 · notifications.emails
- Laravel builds the database with migrations, not db/init.sql: `2026_12_20_000008_p14_notifications_schema`
  is the init.sql change, `db/move-emails.sql` the sheet's statement for an old database. The migration
  tolerates both orders, and `migrate:fresh`, which drops only the `public` schema's tables.
- `search_path` stays `public`: adding `notifications` to it would let plain `emails` work again and hide
  exactly the reach the table test looks for.

## Step 4 · The table test
- `tests/Unit/TableOwnershipTest.php`, two rules, the sheet's regex. Laravel's "main" is `app/Providers`.

## After
- Tests: 109 green (107 + 2 table rules). No HTTP answer changed, so openapi.yaml stays 1.7.0.
- docs/clean-module.md; draw.io page "Modules" redrawn with the two schemas, the shared broker client and
  the rule.
