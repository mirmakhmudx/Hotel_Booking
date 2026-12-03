# The confirmation that was owed

## Step 1: P10's queue, its worker killed after the commit

Laravel's P10 queue is a list in Redis, and `php artisan hotel:notifications` takes one confirmation off it
and sends it. Started with `HOTEL_NOTIFICATIONS=queue` and `HOTEL_EMAIL_SECONDS=10` (ten seconds per email):

- Maya booked R7, 12-14 November: 201, R101. /stats: accepted 1, completed 0, queued 0 - the worker had
  already taken it off the list and was in its ten seconds.
- The worker was killed by its process id (`kill -9`). Started again, it found nothing: /stats still said
  accepted 1, completed 0, queued 0, and no email ever went out. R101 is Confirmed and the deposit is taken.
- Nothing anywhere recorded that an email was owed: once taken off the list, the confirmation lived only in
  the worker's memory. (The counters survived only because they are kept in Redis; they say an email was
  accepted, not which one, and nothing reads them to send it.)

## Step 2: the outbox

`php artisan hotel:outbox` runs the relay and the email service - the Laravel version of the sheet's two loops
inside the app, because `php artisan serve` cannot run a background loop.

- With the broker stopped (`bash bin/broker.sh stop`), Maya's booking of R8 still answered 201 (R102). Note 9001
  waited in the outbox (sent = f), emails was empty, and hotel:outbox said once:
  `Relay: the broker did not answer - trying again every second.` When the broker came back
  (`bash bin/broker.sh start`): `Relay: publishing again.`, `Email for R102 sent (note 9001).`, and the row was sent = t.
- With `HOTEL_CRASH_BEFORE_MARK=1 php artisan hotel:outbox` the worker stopped after publishing note 9002
  (Nora, R103) and before marking it: `HOTEL_CRASH_BEFORE_MARK: note 9002 is published and not marked sent - stopping now.`
  The outbox still said 9002 sent = f.
- Started again normally: `Email for R103 sent (note 9002).` then `Note 9002 again: already handled, no second email.`
  The stream has 9002 twice (`XLEN notes` = 3), XPENDING is 0, and emails has 9001 and 9002 once each.
- Publish first, then mark: a crash can repeat a note, never lose it. The email service's table of handled
  notes is what makes the repeat harmless.
