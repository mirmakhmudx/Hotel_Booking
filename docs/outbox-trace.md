# The confirmation that was owed

Measured on the MacBook: the app on 5080 (`php artisan serve`), PostgreSQL 16 (MacPorts), the cache Redis on
6380 and the broker Redis on 6381 (`bash bin/broker.sh start`).

## Step 1: P10's queue, its worker killed after the commit

Laravel's P10 queue is a list in Redis, and `php artisan hotel:notifications` takes one confirmation off it and
sends it. The app and the worker were started with `HOTEL_NOTIFICATIONS=queue`, the worker also with
`HOTEL_EMAIL_SECONDS=10` (ten seconds per email):

- Nora booked R7, 10-12 February 2029: 201, **R141**. /stats: `notificationsAccepted 1, notificationsCompleted 0,
  notificationsQueued 0` - the worker had already taken it off the list and was in its ten seconds.
- The worker was killed by its process id (`pkill -9 -f hotel:notifications`) and started again. The list was
  empty, completed stayed 0, and no email for R141 ever went out. R141 is Confirmed and its 240 is taken.
- Nothing anywhere records that an email was owed: once taken off the list, the confirmation lived only in the
  worker's memory. (The counters survive only because they are kept in Redis; they say an email was accepted,
  not which one, and nothing reads them to send it.)

## Step 2: the outbox

`php artisan hotel:outbox` runs the relay and the email service - the Laravel version of the sheet's two loops
inside the app, because `php artisan serve` cannot run a background loop.

- With the broker stopped (`bash bin/broker.sh stop`), Omar booked R8, 10-12 May 2029: still 201, **R145**.
  Note **9004** waited in the outbox (`9004 | R145 | f`) and the relay said once that the broker did not answer.
  `bash bin/broker.sh start`: the note was published, emailed, and marked (`9004 | R145 | t`).
- With `HOTEL_CRASH_BEFORE_MARK=1 php artisan hotel:outbox` the worker stopped after publishing note **9005**
  (Nora, R8, 10-12 June 2029: **R146**) and before marking it: the outbox said `9005 | R146 | f`.
- Started again normally, the relay published 9005 a second time and marked it (`9005 | t`). The email service
  sent Nora one email and skipped the second copy ("Note 9005 again: already handled, no second email"):
  `emails` holds 9005 once, while the stream holds every copy (`XLEN notes` = 8).
- Publish first, then mark: a crash can repeat a note, never lose it. The email service's table of handled notes
  is what makes the repeat harmless.
