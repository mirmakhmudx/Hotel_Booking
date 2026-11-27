# The confirmation email, taken out of the request

Measured with `bash tools/queue-trace.sh` on 2026-11-27 13:37. The simulated email sender takes one second
(`HOTEL_EMAIL_SECONDS=1`), like a real mail server. The burst is `php tools/burst.php`: 30 legal
bookings (R7 and R8, one night each, 1 to 15 December), one after another.

PHP note: the sheet's queue lives in the app's memory with a worker thread. `php artisan serve` starts
a new PHP process for every request, so here the queue is a Redis list (bounded by one Lua script) and
the worker is its own process, `php artisan hotel:notifications`. See ADR-004.

## What the email was costing the guest

`HOTEL_QUEUE=none`: the email is sent inside the request, as in P09.

```text
Sending 30 bookings, one after another...

Accepted: 30
Rejected: 0
Slowest booking: 217 ms
Total: 4.2 s

GET /stats
{"searches":0,"databaseQueries":30,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":10,"notificationsRejected":20,"notificationsCompleted":0,"notificationsQueued":10}
```

Every guest waited about a second for a room that was already theirs: the reservation was committed
before the email started.

## With a queue in front of the sender

One booking, same one-second sender, the confirmation handed to the queue:

```text
POST /reservations -> 201 in 0.192188 s
GET /stats -> {"searches":0,"databaseQueries":1,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":1,"notificationsRejected":0,"notificationsCompleted":0,"notificationsQueued":1}
```

The request no longer waits for the mail server. The email is in the queue (queued 1); the worker sends it later.

## Why an unbounded queue is not the answer

`HOTEL_QUEUE_CAPACITY=10000`, one worker sending one email a second:

```text
Sending 30 bookings, one after another...

Accepted: 30
Rejected: 0
Slowest booking: 197 ms
Total: 4.3 s

GET /stats
{"searches":0,"databaseQueries":30,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":15,"notificationsRejected":15,"notificationsCompleted":4,"notificationsQueued":10}
```

Every guest was answered at once, and almost every email is still waiting: nothing refused them.
With a burst of thirty thousand, thirty thousand would wait: the queue grows until Redis runs out of
memory, and then the bookings fail with the emails. The limit would be the machine, not a number we chose.

## With a bound, and counted rejections

Capacity 10 (the default), one worker:

```text
Sending 30 bookings, one after another...

Accepted: 30
Rejected: 0
Slowest booking: 154 ms
Total: 4.1 s

GET /stats
{"searches":0,"databaseQueries":30,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":14,"notificationsRejected":16,"notificationsCompleted":4,"notificationsQueued":9}
```

About twelve seconds later:

```text
GET /stats
{"searches":0,"databaseQueries":30,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":14,"notificationsRejected":16,"notificationsCompleted":14,"notificationsQueued":0}
```

All 30 bookings succeeded. The queue never held more than 10; the confirmations that did not fit were
refused and counted (rejected), never waited for. Once the worker caught up, accepted = completed and
queued = 0. A rejected count above zero in normal running means the bound, the worker count or the
sender is wrong, and queued says which.

## What stopping the worker does

Ten confirmations queued, the worker stopped with Ctrl+C after about two seconds. With the drain:

```text
Notification worker: one confirmation at a time, the queue holds 10 (redis). Ctrl+C drains, then stops.
Stopping with 10 confirmations accepted and 4 sent so far...
Draining the notification queue: 6 to go
Notification worker stopped.
accepted=10 rejected=0 completed=10 queued=0
Nobody was owed an email.
```

Without it (`--no-drain`):

```text
Notification worker: one confirmation at a time, the queue holds 10 (redis). Ctrl+C stops at once.
Stopping with 10 confirmations accepted and 4 sent so far...
(no drain)
Notification worker stopped.
accepted=10 rejected=0 completed=4 queued=6
accepted == completed + queued: True (6 still queued: they are lost if Redis stops)
GET /stats -> {"searches":0,"databaseQueries":10,"cacheHits":0,"cacheMisses":0,"notificationsAccepted":10,"notificationsRejected":0,"notificationsCompleted":4,"notificationsQueued":6}
```

Without the drain the counters still balance (accepted = completed + queued): nothing is lost yet,
the rest is still in Redis. A drain makes a polite stop owe nobody an email; it is limited by
`--drain-seconds` (30), so a queue that is still being filled cannot hang a deploy.

## What this design still loses

- The reservation is in PostgreSQL; the confirmation is only in Redis memory (docker-compose.yml
  starts Redis without saving to disk). If Redis restarts or crashes, every queued confirmation is gone,
  and no counter changes and nothing is logged: the guests have a room and nobody owes them anything
  on record.
- `kill -9` of the worker loses the one confirmation it was sending (taken off the queue, never
  completed). That one does show: accepted stays above completed + queued.
- Under a burst, refused confirmations are lost on purpose. They are counted, which is what makes
  the loss visible, not what makes it acceptable.
- The honest fix: write the job into the database in the same transaction as the booking, so the two
  are saved or lost together. That is the transactional outbox, and P17 builds it.
