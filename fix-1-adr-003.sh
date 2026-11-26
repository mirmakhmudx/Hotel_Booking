#!/usr/bin/env bash
# Fix 1: create docs/adr-003-booking-concurrency.md (P09 Step 8) and point the other docs at it.
#
# Usage, from the project folder (the one that contains 'artisan'):
#   bash fix-1-adr-003.sh
# If the ADR already exists, the script stops. FORCE=1 bash fix-1-adr-003.sh overwrites it.
# Works on macOS and Linux (uses perl, not sed -i).

set -euo pipefail

if [ ! -f artisan ] || [ ! -d docs ]; then
  echo "Run this from the project folder (the one that contains 'artisan' and 'docs/')."
  exit 2
fi

ADR=docs/adr-003-booking-concurrency.md

if [ -f "$ADR" ] && [ -z "${FORCE:-}" ]; then
  echo "$ADR already exists. Run with FORCE=1 to overwrite it."
  exit 1
fi

cat > "$ADR" <<'EOF'
# ADR-003: Protect the booking rule in the database

- Status: accepted
- Date: 2026-11-26
- Supersedes: nothing. Extends ADR-001 (the modular monolith) and ADR-002 (the cache).

## Context

The booking rule (R3, S2) is: a room never has two Confirmed reservations covering
the same night. Until P09 the rule lived only in `BookingService::reserve`, which
checked for an overlap (`hasOverlap`) and then saved (`save`). With one request at
a time it held. With two requests at the same moment it did not: both read
"no clash", both inserted, and R7 was double-booked. `tools/race-http.php`
reproduces it on every run (Maya 201 R101, Omar 201 R102, 2 Confirmed rows), and
`docs/interleaving.md` has the statement-by-statement trace.

The anomaly is write skew (check-then-act). Repeatable Read does not stop it,
because no row that either request read ever changed. `SELECT ... FOR UPDATE` on
the reservations does not stop it either: at check time there is no overlapping
row to lock.

## Decision

1. Enforce the rule in PostgreSQL with an exclusion constraint. It is created by
   the migration `2026_11_01_000004_protect_the_last_seat.php` through
   `App\Hotel\Reservations\Internal\NoDoubleBookingConstraint`:

```sql
CREATE EXTENSION IF NOT EXISTS btree_gist;

ALTER TABLE reservations
    ADD CONSTRAINT reservations_no_double_booking
    EXCLUDE USING gist (
        room_id WITH =,
        daterange(check_in, check_out, '[)') WITH &&
    ) WHERE (status = 'Confirmed');
```

   `daterange(..., '[)')` is the same half-open stay as `DateRange`: the check-out
   day is free (R3), and Cancelled rows do not block (R4).

2. Keep a check in front of the constraint, so the ordinary case gets a readable
   `409 Unavailable` and not a database error. In this project the check is
   `ReservationStore::placeIfFree()` with the default strategy `lock`
   (`HOTEL_CONCURRENCY=lock`): a short transaction locks the room's row
   (`SELECT ... FOR UPDATE` on `rooms`, `lock_timeout` 5 s), checks, saves and
   commits. Nothing slow (no email) happens inside that transaction.

The constraint is what makes the rule true. The check is what makes the answer
polite.

## Alternatives considered

Measured with `php artisan hotel:race --strategy=all --pairs=100`
(each pair is two real PHP processes) and by hand in psql (`docs/interleaving.md`).

- **In-process lock** (one request at a time inside one PHP process, the list
  store in `--race`). Correct with one instance, worthless with two: with the app
  on ports 5080 and 5081 against one database, the race tool double-booked R7
  again (2 Confirmed rows). Each process has its own lock and neither waits for
  the other. Rejected: `docs/capacity.md` assumes we can add instances.

- **Optimistic version check** (`rooms.version`, `UPDATE ... WHERE version = v`).
  Correct on its own (0 of 100 double bookings). Nobody waited (every statement
  0.2 to 2.5 ms), but the loser did its work twice, and the version also moves
  for bookings of the same room on other dates (false conflicts). After 3 failed
  attempts it gives up with `TooMuchContention`. Kept as a selectable strategy,
  not as the default: it is still only code, and only code that remembers to use
  it obeys it.

- **Atomic conditional insert** (`INSERT ... SELECT ... WHERE NOT EXISTS`).
  Not a repair on its own: without the constraint it double-booked in 93 of 100
  pairs, because two statements at the same instant cannot see each other's
  uncommitted row. Correct only together with the constraint.

- **Constraint alone, no check in front.** Correct (0 of 100), but the loser
  gets SQLSTATE 23P01 instead of a clean `Unavailable`, and with truly
  simultaneous inserts PostgreSQL may report a deadlock (40P01) instead.
  Rejected as the only layer; kept as the last layer.

- **Serializable isolation.** Correct and needs no schema change, but every
  transaction in the app would have to catch serialization failures and retry.
  Larger than this one rule needs. Worth revisiting if a second write-skew rule
  appears.

Why the row lock and not the guard-row lock of the activity sheet: `rooms` already
has one row per room, so no extra `room_booking_guard` table must be kept in step
with the room list. The cost is the same: the second booking for a room waits.

## Consequences

- The rule is true for every code path that writes a reservation, including a
  psql session (a direct overlapping INSERT is refused with
  `conflicting key value violates exclusion constraint "reservations_no_double_booking"`)
  and any future endpoint or job. `tests/Feature/DatabaseRefusesOverlapTest.php`
  keeps this true; `tests/Feature/ConcurrentBookingTest.php` runs real
  two-process races.
- With two instances the race tool now gives one `201 Created` and one
  `409 Conflict`, and exactly one Confirmed row.
- Bookings of the same room are serialised: in the psql experiment the second
  session waited 7.0 s at its `FOR UPDATE` for a room it was never going to get.
  `lock_timeout` caps the wait at 5 s in the app.
- The constraint could not be switched on over dirty data. With the two
  Confirmed R7 rows from Step 1 still in the table, the `ALTER TABLE` failed with
  `could not create exclusion constraint "reservations_no_double_booking"`.
  It worked only after `UPDATE reservations SET status = 'Cancelled' WHERE id = 2;`
  (R102). A real hotel would first have to phone one of the two guests. The
  migration now refuses to run, with an explanation, while such pairs exist.
- Writing a reservation also maintains a GiST index. At the load in
  `docs/capacity.md` (a booking every few seconds) this does not matter.
- The constraint only covers a rule that lives inside the `reservations` table.
  A rule that spans tables needs the lock, the version check or Serializable.
- Known gaps, to fix next:
  - Only the `atomic` strategy turns a 23P01 refusal into `Unavailable`. In the
    `lock` and `optimistic` paths a refusal, a `TooMuchContention` or a
    `lock_timeout` would reach the guest as a 500.
  - `hotel:demo --race` and `hotel:race --without-constraint` drop the
    constraint on the real database for their run, so the app itself still has
    a path that lifts the rule.
- `rooms.version` is a Rooms column used by Reservations code; a table owned by
  Reservations would be a cleaner border.

## When to revisit

- When a second rule needs protecting that does not fit in one table.
- When bookings become frequent enough for the row-lock wait or the GiST index
  writes to show up in a measurement (P23 load test).
- When reservations are written by more than one service: then the constraint is
  no longer the last line of defence but the only thing that holds the rule.
EOF

echo "Created $ADR"

# Point the other docs at the ADR (only if they do not mention it yet).
add_after() { # add_after FILE MATCH_TEXT NEW_LINE
  local file="$1" match="$2" line="$3"
  [ -f "$file" ] || return 0
  if grep -q "adr-003-booking-concurrency.md" "$file"; then
    echo "  $file already mentions the ADR, unchanged"
    return 0
  fi
  if grep -qF "$match" "$file"; then
    MATCH="$match" LINE="$line" perl -0pi -e 's/(\Q$ENV{MATCH}\E[^\n]*\n)/$1$ENV{LINE}\n/' "$file"
    echo "  $file: added a line pointing at the ADR"
  else
    printf '\n%s\n' "$line" >> "$file"
    echo "  $file: appended a line pointing at the ADR"
  fi
}

add_after docs/design-notes.md \
  "See docs/p09-protect-the-last-seat.md" \
  "Decision: docs/adr-003-booking-concurrency.md (the constraint, the row lock in front of it, the rejected repairs and their costs)."

add_after docs/requirements.md \
  "P09 fixes it in the database" \
  "The decision and its costs: docs/adr-003-booking-concurrency.md."

echo
echo "Done. Check with: git diff --stat && cat $ADR"
