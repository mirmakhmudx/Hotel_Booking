# The interleaving that double-books R7

## What I ran

App started with `HOTEL_CONCURRENCY=unprotected HOTEL_SLOW_STEP=1` and the database constraint
`reservations_no_double_booking` dropped (so nothing but the application code stands in the way).
`php tools/race-http.php` sends two `POST /reservations` for room R7, 2026-11-12 to 2026-11-14,
at the same moment: Maya first, Omar 500 ms later.

```text
Two bookings for R7, 2026-11-12 to 2026-11-14, sent at the same moment.

Maya -> 201 Created   {"id":"R101","status":"Confirmed","notificationFailed":false}
Omar -> 201 Created   {"id":"R102","status":"Confirmed","notificationFailed":false}

Confirmed reservations for R7 on 12-14 Nov: 2
DOUBLE BOOKED: the room has two confirmed reservations for the same nights.
```

## The interleaving, statement by statement

In `EloquentReservationStore::unprotected()` the check and the save are two separate statements and
there is no transaction around them: every statement commits by itself. The pause is
`HOTEL_SLOW_STEP` (1 s) between them. It does not create the bug, it only makes the gap easy to hit.

| # | Maya's request | Omar's request | What the database holds |
|---|---|---|---|
| 1 | `SELECT ... FROM reservations WHERE room_id = R7` -> 0 rows, so no clash | | no confirmed reservation for R7 |
| 2 | (pause, 1 s) | | unchanged |
| 3 | | `SELECT ... FROM reservations WHERE room_id = R7` -> 0 rows, so no clash | unchanged: Maya has inserted nothing yet |
| 4 | | (pause, 1 s) | unchanged |
| 5 | `INSERT` R101 (autocommit) | | R101 Confirmed, visible to everyone |
| 6 | | `INSERT` R102 (autocommit) | R101 and R102 both Confirmed for the same nights |

Both requests read "no clash" and both were telling the truth when they read it. The gap between
row 1 and row 5 is the whole bug: the check and the save are two separate steps, and another
request fits between them.

## Which anomaly this is

Write skew (check-then-act). Each request reads a set of rows (the Confirmed reservations of R7
that overlap the stay), finds it empty, and then inserts a different row. Nobody overwrites anybody
else's row, so it is not a lost update. Raising the isolation level to Repeatable Read would not
stop it either: no row either request read ever changed. (Here it is even simpler, because the two
statements are not in one transaction at all.) Only Serializable would catch the pattern, by
aborting one transaction.

## The invariant this breaks

> A room never has two Confirmed reservations covering the same night. (R3 / S2)

## Why locking the reservation rows cannot fix it

`SELECT ... FOR UPDATE` on the overlapping reservations locks the rows the query returns, and at
check time the query returns none. You cannot lock a row that does not exist yet. That is why the
lock strategy in this project locks the **room row** (`rooms`), which always exists.

## The four repairs, and what each one cost

| Repair | Did it stop the double booking? | What it cost, measured |
|---|---|---|
| In-process lock (in PHP: one request at a time inside one process) | With one process, yes. With two instances, no: each process has its own, nothing is shared. | Nothing, and worth nothing once there are two processes. |
| `SELECT ... FOR UPDATE` on the room row | Yes | Omar waited 7.0 seconds at his FOR UPDATE for a room he was never going to get. Every booking for a room queues behind the one in front, for as long as that transaction lasts (the app caps it with lock_timeout 5s, and nothing slow such as an email may happen inside). |
| Optimistic version check (`rooms.version`) | Yes | Nobody waited: every statement took 0.2 to 2.5 ms. Both sessions read version = 0 without a lock. Omar claimed it first (UPDATE ... WHERE version = 0 matched 1 row) and inserted. The UPDATE of Maya matched 0 rows, so she rolled back and did her work a second time: her second read saw version = 1 and 1 overlapping booking, so she was refused. Cheap when clashes are rare, wasteful when common. The version also moves for non-overlapping dates of the same room (a false conflict). The app retries at most 3 times, then TooMuchContention. |
| Exclusion constraint | Yes | Only covers a rule that fits inside one table. It could not be switched on over dirty data: with two Confirmed rows for R7 on 12-14 Nov already in the table, PostgreSQL refused the ALTER TABLE, and it worked only after one of the two was cancelled. The app must treat the refusal (SQLSTATE 23P01) as Unavailable: the atomic strategy does, the unprotected demo code does not catch it, so the database error reaches the caller. A direct INSERT typed into psql was refused as well, so no code path can bypass it. |

## Step 3 and 4: a lock inside the app

PHP runs one request's code at a time inside one process, so the list store (`InMemoryReservationStore`)
does not pause between the check and the save in the protected strategies: that is its version of a
lock. `ConcurrencyStrategyInMemoryTest` checks it, and it is a **simulation** (no database), not proof
of a real repair.

Two instances (ports 5080 and 5081) against one PostgreSQL, `HOTEL_CONCURRENCY=unprotected`,
`HOTEL_SLOW_STEP=1`, constraint off. `php tools/race-http.php http://localhost:5081`:

```text
Two bookings for R7, 2026-11-12 to 2026-11-14, sent at the same moment.
Maya -> http://localhost:5080   Omar -> http://localhost:5081

Maya -> 201 Created   {"id":"R101","status":"Confirmed","notificationFailed":false}
Omar -> 201 Created   {"id":"R102","status":"Confirmed","notificationFailed":false}

Confirmed reservations for R7 on 12-14 Nov: 2
DOUBLE BOOKED: the room has two confirmed reservations for the same nights.
```

Where does a rule have to live if several processes must obey it? In the thing they share: the
database. An in-memory lock lives in one process only; a second instance has its own and neither
waits for the other.

## Step 3 and 4: a lock inside the app

PHP runs one request's code at a time inside one process, so the list store (`InMemoryReservationStore`)
does not pause between the check and the save in the protected strategies: that is its version of a
lock. `ConcurrencyStrategyInMemoryTest` checks it, and it is a **simulation** (no database), not proof
of a real repair.

Two instances (ports 5080 and 5081) against one PostgreSQL, `HOTEL_CONCURRENCY=unprotected`,
`HOTEL_SLOW_STEP=1`, constraint off. `php tools/race-http.php http://localhost:5081`:

```text
Two bookings for R7, 2026-11-12 to 2026-11-14, sent at the same moment.
Maya -> http://localhost:5080   Omar -> http://localhost:5081

Maya -> 201 Created   {"id":"R101","status":"Confirmed","notificationFailed":false}
Omar -> 201 Created   {"id":"R102","status":"Confirmed","notificationFailed":false}

Confirmed reservations for R7 on 12-14 Nov: 2
DOUBLE BOOKED: the room has two confirmed reservations for the same nights.
```

Where does a rule have to live if several processes must obey it? In the thing they share: the
database. An in-memory lock lives in one process only; a second instance has its own and neither
waits for the other.

## Step 7: the exclusion constraint

The constraint did not switch on over the old double booking:

```text
ERROR:  could not create exclusion constraint "reservations_no_double_booking"
DETAIL:  Key (room_id, daterange(check_in, check_out, '[)'::text))=(1, [2026-11-12,2026-11-14)) conflicts with key (room_id, daterange(check_in, check_out, '[)'::text))=(1, [2026-11-12,2026-11-14)).
```

After `UPDATE reservations SET status = 'Cancelled' WHERE id = 2;` the same statement printed
`ALTER TABLE`. (A real hotel would first have to call one of the two guests.)

A booking typed straight into psql, with the app not involved at all, is refused:

```text
ERROR:  conflicting key value violates exclusion constraint "reservations_no_double_booking"
DETAIL:  Key (room_id, daterange(check_in, check_out, '[)'::text))=(1, [2026-11-13,2026-11-15)) conflicts with existing key (room_id, daterange(check_in, check_out, '[)'::text))=(1, [2026-11-12,2026-11-14)).
```

`tests/Feature/DatabaseRefusesOverlapTest.php` keeps this true: an overlapping `save()` without the
pre-check is refused with SQLSTATE 23P01 (3 tests, 8 assertions, all passing). The real two-process
races stay in `ConcurrentBookingTest`.
