# Two databases, one booking

The hotel database is `hotel_booking`; the payments database is `hotel_payments` (db/payments.sql), a
second database on the same PostgreSQL that commits on its own. Terminal 2 is `bash bin/payments.sh hotel`,
Terminal 3 is `bash bin/payments.sh psql`.

Laravel's reservations table has no text id: R901 is the row with id 801 (`'R' || (100 + id)`), and a
booking names its guest and room by id.

## One after the other (Step 2)

Omar books R8 for the night of 24 December: booking R901 and a deposit of 120 EUR.

```sql
-- Terminal 2 (hotel)
BEGIN;
INSERT INTO reservations (id, guest_id, room_id, check_in, check_out, status)
VALUES (801, (SELECT id FROM guests WHERE email = 'omar@example.com'), (SELECT id FROM rooms WHERE number = 'R8'),
        '2026-12-24', '2026-12-25', 'Confirmed');
-- Terminal 3 (payments)
BEGIN;
UPDATE accounts SET balance = balance - 120 WHERE guest_email = 'omar@example.com' AND balance >= 120;
INSERT INTO payments VALUES ('R901', 'omar@example.com', 120);
-- Terminal 2
COMMIT;
-- Terminal 3: the app dies before its COMMIT
\q
```

| Moment | Hotel database | Payments database |
|--------|----------------|-------------------|
| Both pieces of work done | R901 written, not committed | 120 taken from Omar, payment written, not committed |
| The hotel database commits | R901 committed: everybody can see it | still not committed |
| The app dies before the second COMMIT | R901 Confirmed | the transaction is rolled back: no payment, Omar still has 500.00 |

A booking with no payment. Nothing anywhere records that the two belonged together, so nothing will ever
finish the second half. The only repair is by hand - `DELETE FROM reservations WHERE id = 801` - and only
if somebody notices.

## Promises first (Step 2)

The same booking, R902 (id 802), with `PREPARE TRANSACTION 'booking-R902'` and `'payment-R902'` instead
of `COMMIT`; then both psql sessions quit and open again.

| Moment | Hotel database | Payments database |
|--------|----------------|-------------------|
| Both prepared | booking-R902: nobody can see it (`r902_visible = 0`) | payment-R902: Omar still shows 500.00 |
| Both psql sessions closed | still prepared | still prepared |
| Decision written | decisions: R902 commit | - |
| COMMIT PREPARED on both | R902 Confirmed | 120.00 taken, Omar has 380.00 |

The promises outlived the sessions that made them. Whoever comes back - you, or a restarted coordinator -
can finish the job, because each side is still holding its half.

## The coordinator in the app (Step 3)

| Request | Answer | Hotel database | Payments database |
|---------|--------|----------------|-------------------|
| nora-r8.json | 201 R101 | R101, decisions: R101 commit | 240.00 taken, Nora has 260.00 |
| ali-r7.json | 402 DepositDeclined | nothing | nothing - Ali still has 100.00 |
| maya-r8.json, `bash bin/payments.sh stop` | 503 NotBooked, in 0.05 s | nothing | not answering |
| maya-r8.json, after `bash bin/payments.sh start` | 201 R104 | R104, decisions: R104 commit | 240.00 taken, Maya has 260.00 |

The ids jump from R101 to R104: the 402 and the 503 took ids from the sequence and were rolled back. A
sequence never gives a number back. Nothing is left prepared: `bash bin/payments.sh prepared` is empty.

## The coordinator killed between the phases (Step 5)

`HOTEL_CRASH_BETWEEN_PHASES=1 php artisan serve --port=5080 --no-reload` (artisan serve passes a shell
variable to its server only with `--no-reload`). Maya booked R7 for 12-14 November:

- curl: `(52) Empty reply from server` - the app stopped the way a crash does (SIGKILL), and `artisan serve` with it.
- The app's last line: `HOTEL_CRASH_BETWEEN_PHASES: booking-R106 and payment-R106 are prepared and the decision is written; stopping before either database is told.`
- `pg_prepared_xacts`: booking-R106 in hotel_booking, payment-R106 in hotel_payments. Maya's balance still showed 260.00.
- The decisions table: R106 commit.

The app was started normally, and Omar booked R7 for 13-15 November. The 13th is one of Maya's nights.

| What | What we saw |
|------|-------------|
| Who waits | Omar's `select * from "rooms" where "id" = $1 ... for update` - `Lock`, `transactionid`, blocked by `{0}`: no process at all, a promise |
| The locks with no pid, hotel database | RowShareLock on rooms (the row P09's lock strategy locked) and guests, RowExclusiveLock on reservations and its sequence, the overlap index, the transaction id |
| The locks with no pid, payments database | RowExclusiveLock on accounts, accounts_pkey and payments, the transaction id |
| Omar's answer | **503 Busy in 5.3 s**: P09's `lock_timeout = '5s'` gave up on the room's row. Every retry got the same until the promise was finished |
| With `HOTEL_CONCURRENCY=atomic` | no row lock and no timeout: Omar's INSERT waited on the overlap rule with no end, as in the sheet (`curl --max-time 8`: `000`) |

How it was finished: the decisions table said **R106: commit**, so

```sql
COMMIT PREPARED 'booking-R106';   -- Terminal 2
COMMIT PREPARED 'payment-R106';   -- Terminal 3
```

Omar's next try answered **409 Unavailable**: R7 for those nights is Maya's. Maya has 20.00, Omar still
500.00 (his deposit was never committed), and `pg_prepared_xacts` is empty.

| The decisions table says | On both databases | Why |
|---|---|---|
| commit | COMMIT PREPARED | The app decided before it died. A database may already have been told; finishing the other way would split the job. |
| nothing for that reservation | ROLLBACK PREPARED | The decision is always written first, so nobody can have been told to commit. |
| abort | ROLLBACK PREPARED | The app decided to undo it. |
