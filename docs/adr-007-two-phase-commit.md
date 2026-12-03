# ADR-007: a booking and its deposit commit together, with two-phase commit

## Status
Superseded by ADR-008 (P12c). Accepted in P12b.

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
