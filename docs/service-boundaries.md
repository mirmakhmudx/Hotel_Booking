# Service boundaries

P13: which part of the hotel app deserves its own service. Every row below comes from this Laravel app on
this laptop (no Docker: PostgreSQL 16 from MacPorts, two Redis servers), not from the sheet's example.
The database was not emptied for P13 - it holds every booking since P07 - so the ids here are R149 and
R150 and the notes 9006, not the sheet's R101-R103 and 9001-9003.

## What runs today

The booking that was traced: Nora, R8, 20-22 Nov 2030 - `201 {"id":"R149","status":"Confirmed"}`.

| Store | Runs where | Tables or keys | Written by |
|---|---|---|---|
| Hotel app: the API | `php artisan serve --port=5080` (one PHP process per request) | nothing of its own | - |
| Hotel app: relay + email service | `php artisan hotel:outbox`, a second process from the same code | nothing of its own | - |
| hotel database `hotel_booking` | PostgreSQL 16, port 5432 (Docker: `db`, 5433) | reservations, saga_runs, idempotency_keys | the API and the saga (`EloquentReservationStore`, `PostgresSagaLog`, `PostgresIdempotencyStore`) |
| | | guests | the API (`Guest::firstOrCreate` in `HotelApiController`) |
| | | outbox | the saga writes the note (`OutboxNotificationSender`); the relay marks it sent (`PostgresOutbox`) |
| | | emails | the email service (`PostgresEmailLog`) |
| | | clashes | the API, when two edits of a special request clash (`EloquentReservationStore::keepClash`) |
| | | rooms | migrations and seeders; the front desk sets `in_service` by hand (`EloquentFrontDesk` reads it) |
| | | decisions | nobody since P12c: P12b's two-phase-commit log, kept by its migration |
| | | cache, jobs, sessions, users ... | Laravel itself; the hotel code does not use them |
| replica | PostgreSQL 16, port 5434 (`bin/replica.sh`) | a copy of `hotel_booking` | PostgreSQL itself (streaming replication) |
| card company `hotel_payments` | same PostgreSQL server, its own database (Docker: `payments`, 5435) | accounts, charges | the card company code, when the saga asks (`PostgresCardCompany`) |
| cache | Redis, port 6380 | copies of search answers and the version that retires them; `/stats` counters; P10's queue | the API |
| broker | Redis, port 6381, appendfsync always (`bin/broker.sh`) | the stream `notes` | the relay |

What the stores held for R149 (psql on `hotel_booking`, and `bin/broker.sh`):

```
 id   | event            | reservation_id | sent
------+------------------+----------------+------
 9006 | BookingConfirmed | R149           | t

 note_id | reservation_id
---------+----------------
    9006 | R149
```

Four parts of one code base write to the hotel database: the API, the saga, the relay and the email
service. Three of them belong to the booking; the email service does not.

Laravel differs from the sheet in one place: the relay and the email service already run in their own
process (`hotel:outbox`), because `artisan serve` cannot keep a loop running. So a crash in the email loop
does not take the API down today. But it is the same code base, the same deploy and the same database:
every email change is still a release of the booking app, and both processes are restarted with it.

## One change, three ways

### Marketing rewrites the confirmation email

| What happens | Monolith | Modular monolith (today) | Microservices |
|---|---|---|---|
| Which code changes | The email code, and anything else that touches it - nothing stops other code from calling it | Only `app/Hotel/Notifications`; `ArchitectureTest` proves nothing else uses its `Internal` classes | Only the notification service |
| What is released | The whole app | The whole app | The notification service alone |
| What restarts | The API and `hotel:outbox` | The same: one code base, one deploy | The notification service; bookings keep running |
| Who must agree on the day | Everybody | The booking team and marketing | Marketing alone |
| What a mistake can stop | Anything | Anything the deploy touches (Laravel: the email loop's process alone if it only crashes at run time) | Emails, which can wait (Step 4) |

### The booking team changes the rule for overlapping stays

| What happens | Monolith | Modular monolith (today) | Microservices |
|---|---|---|---|
| Which code changes | `BookingService`, and any other code that checks overlaps on its own | `BookingService` and the `reservations_no_double_booking` constraint, inside Reservations | The booking service and its database |
| What is released | The whole app | The whole app | The booking service - which is where the API is, so almost everything guests touch |
| What restarts | The API and `hotel:outbox` | The API and `hotel:outbox` | The booking service; the email service keeps sending |
| Who must agree on the day | Everybody | The booking team and marketing | The booking team alone |
| What a mistake can stop | Anything | Bookings | Bookings - the same as today |

Microservices help the email change only. It belongs to another team and changes every week, and nothing
the booking waits for is in it. The overlap rule belongs to the team that already owns the API: taking it
out restarts the same thing it restarts today, and adds a network crossing on every booking.

## Who owns what

| Capability | Module | Owner | Data it owns | What it needs from others | How it gets it |
|---|---|---|---|---|---|
| Sell each room once | Rooms, Reservations | booking team | rooms, reservations, guests, saga_runs, idempotency_keys, clashes | the deposit | a call to the card company |
| Take and refund deposits | Payments | booking team | none: the card company owns accounts and charges; saga_runs keeps the charge id | the guest's money | a call |
| Tell the guest | Notifications | marketing team | emails | guest email, room, dates | an event: the note on the broker |
| Remember that an email is owed | the outbox and its relay | booking team | outbox | - | written in the booking's own transaction |

On the wrong side of the line: `emails` is the email service's table, kept in the booking team's database
and schema. And the code that writes `outbox` still sits in the Notifications folder
(`app/Hotel/Notifications/Internal/Outbox/`) - P14 moves it.

The draw.io page "Service boundaries" draws this table: solid arrows are calls, dashed arrows events.

## What fails with what

Both runs: 20 Dec 2026, the app on 5080 and `hotel:outbox` running the whole time.

- Broker stopped (an event): `bash bin/broker.sh stop`, then Nora booked R8 for 20-22 Nov 2030. R149 was
  answered `201` in 0.29 s. Note 9006 waited in the outbox with `sent = f`; `hotel:outbox` printed
  "Relay: the broker did not answer - trying again every second." After `bash bin/broker.sh start` it was
  published within seconds ("Email for R149 sent (note 9006).") and `emails` had 9006. The email's failure
  stayed on its side of the line: the broker is not in the booking's failure domain.
- Card company stopped (a call): `bash bin/payments.sh stop`, then Nora booked R7 for the same nights. R150
  was answered `503 DepositUnconfirmed` and Cancelled at once; its run stayed `compensating` with
  `r-R150` owed. After `bash bin/payments.sh start` and a restart of the app
  (`php artisan hotel:recover && php artisan serve --port=5080`) it printed
  "Recovery: R150 was compensating, now compensated." and the card company held `c-R150 | void | 0.00`:
  Nora paid nothing for it. Because the booking waits for it, the card company is in the booking's
  failure domain.

The 503 came after 0.15 s, not the sheet's 6 s. Here the card company's database refuses the connection
at once (`ALLOW_CONNECTIONS false`), so there is no timeout to wait out; a card company that hangs instead
of refusing would make the guest wait for the whole retry budget.
