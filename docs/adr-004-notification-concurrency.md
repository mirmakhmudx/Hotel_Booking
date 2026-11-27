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
- If Redis cannot be reached at all, a booking answers 500 and nothing is saved: the P08 counters
  (GET /stats) live in Redis too and fail before the save. The data stays consistent, but the app
  depends on Redis being up. R6 (booking Accepted, `notificationFailed: true`) covers only the queue
  failing on its own.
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
