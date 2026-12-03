#!/usr/bin/env bash
# P12 docs: your Mac's measurements in docs/replica-lag.md, ADR-006 and the P12 design notes.
# Run from the project folder, after p12.sh:   bash p12-docs.sh
set -euo pipefail
if [ ! -f artisan ] || [ ! -f docs/adr-006-read-replica.md ]; then
  echo "Run this from the project folder, after p12.sh."; exit 2
fi
if ! grep -q "Over real HTTP with replay paused" docs/design-notes.md || ! grep -q "about ten times the worst burst" docs/adr-006-read-replica.md; then
  echo "These docs were already changed (or p12-docs.sh already ran). Nothing was changed."; exit 0
fi
cat > docs/replica-lag.md <<'P12_DOCS_EOF'
# How far behind the replica runs

Measured with `bash bin/replica.sh lag` on the MacBook Pro: PostgreSQL 16.15 (Homebrew), the primary on
5432 and one streaming replica on 5434 (`bash bin/replica.sh setup`), both on the same laptop.

| Moment | replay_lag | bytes_behind |
| --- | --- | --- |
| Nothing happening | 1.109 s (old) | 0 |
| Straight after inserting 200 000 rows | 0.268 s | 8 663 048 |
| One second later | 0.060 s | 0 |

Three bursts of 200 000 rows took **900, 1164 and 836 ms** until the replica had the last row
(measured from the app's side: the INSERT started, then `SELECT count(*)` on the replica polled until
it answered 200 000).

The first row shows why one number cannot be trusted on its own: with nothing happening, replay_lag
said 1.1 seconds while bytes_behind said 0. The replica had just been started again after three days
(`check` showed `state = catchup`), and replay_lag keeps the lag of the last change it confirmed until
a new one arrives. Straight after the burst it was the other way round: replay_lag said 0.27 s while
8.6 MB were still not applied. So **I trust bytes_behind**: it is the distance between two positions in
the same log, measured now, and it cannot be stale. replay_lag is only honest once the replica has
confirmed the latest change.

So a read sent to the replica within about a second of a large write can miss it, and a read within a
millisecond or two of a single booking can too. The 5-second read-your-writes window is about four
times the slowest burst measured here.

`now() - pg_last_xact_replay_timestamp()` on the replica is not a lag: it is the time since the last
replayed change, so on a quiet system it grows while the replica is perfectly current.

## When a machine stops (Step 5)

- **Experiment 1 - asynchronous, as built:** `bash bin/replica.sh stop`. `GET /reservations/R133` answered
  200 with `Hotel-Read-From: primary` (the read fell back), and Nora's booking of R7 (10-12 June 2027)
  answered 201 in 0.15 s: bookings never needed the replica. `bash bin/replica.sh start` and it caught up from the slot.
- **Experiment 2 - every commit waits for the replica** (`bash bin/replica.sh sync`: `synchronous_standby_names = '*'`,
  `synchronous_commit = remote_apply`, `sync_state = sync`): Nora's booking of R8 answered 201 in 0.18 s while the
  replica ran. With the replica stopped, Ali's booking (R7, 1-3 July 2027, `curl --max-time 10`)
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

## Read your own writes, over real HTTP (Steps 3-4)

With replay paused (`bash bin/replica.sh pause`), Maya booked R8 for 10-12 May 2027 and got 201, R133 and the
cookie `hotel-wrote-at=1796052918835`. Straight away:

| Who reads R133 | Answer | Hotel-Read-From |
| --- | --- | --- |
| Omar (no cookie) | 404 "There is no reservation R133." | replica |
| Maya (with the cookie) | 200 | primary |
| Maya, 6 seconds later | 404 | replica |

After `bash bin/replica.sh resume` the same GET answered 200 from the replica.
P12_DOCS_EOF
echo "Wrote docs/replica-lag.md"
cat > docs/adr-006-read-replica.md <<'P12_DOCS_EOF'
# ADR-006: reads that may be a moment old go to a replica

## Status
Accepted (P12)

## Context
The hotel app sends every read and every write to one PostgreSQL. Reads far outnumber writes:
every booking is preceded by searches, and every booking page is refreshed. A second PostgreSQL that
copies the first (a streaming replica, `bin/replica.sh` or the `replica` service in
docker-compose.yml) can take the reads - but it copies a moment later. Measured in
docs/replica-lag.md, the replica was 0 bytes behind when nothing was happening and up to 1164 ms
behind straight after a burst of 200 000 rows (900, 1164, 836 ms). A guest who books and refreshes
within that moment is told her booking does not exist (Step 3 reproduced it by pausing replay: 404,
"There is no reservation R133.", `Hotel-Read-From: replica`).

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
`HOTEL_READ_YOUR_WRITES_SECONDS` changes the window. 5 s is about four times the worst burst measured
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
P12_DOCS_EOF
echo "Wrote docs/adr-006-read-replica.md"
cat > docs/design-notes.md <<'P12_DOCS_EOF'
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
P12_DOCS_EOF
echo "Wrote docs/design-notes.md"
echo; echo "Done. Check with: git diff docs/"
