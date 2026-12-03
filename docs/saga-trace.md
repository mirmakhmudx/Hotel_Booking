# The booking as a saga

Measured on the MacBook, with the card company's database `hotel_payments` (`bash bin/payments.sh setup`).

## Step 3: hold, charge, confirm

| Booking | What happened | saga_runs | Card company |
|---|---|---|---|
| R145, Omar, R8, 10-12 May 2029 | 201 | done, Booked | c-R145 charge 240.00 |
| Maya, R8, 10-12 April 2029 | 402 DepositDeclined: 20.00 left on her card after R140 and R142 (240 each) | compensated, DepositDeclined | declined 0.00 |

The declined reservation is Cancelled, written in the same transaction as the decision - the room did not wait,
and the same request after Maya's card was topped up booked the room (Step 2's bookings). Ali, with 100 on his
card, gets the same 402 (tests/Feature/SagaApiTest.php and CardCompanyPostgresTest.php).

## Step 4: a later step refused

- Nora booked R8, 20-22 August 2029, with `HOTEL_CRASH_AFTER_CHARGE=1 php artisan serve --port=5080 --no-reload`.
  The card company took 240 under **c-R148** and the app died: curl got no answer (`000`), the run stayed at
  `room_reserved`, R148 Pending.
- While the app was down, R148 held R8: an overlapping booking (Omar, 21-23 August) typed in psql was refused by
  `reservations_no_double_booking` - Pending holds the room, with no app running at all.
- R8 out of service (`UPDATE rooms SET in_service = false`), Nora's card closed (`UPDATE accounts SET closed = true`),
  then `php artisan hotel:recover`: **`Recovery: R148 was room_reserved, now stuck.`** The charge was asked again
  under c-R148 and answered from the card company's record - still one row, `c-R148 | charge | 240.00`. R148 was
  Cancelled; the refund r-R148 was refused because the card is closed. Nora: `260.00 | closed`.
- The in-tray (`SELECT * FROM saga_runs WHERE state NOT IN ('done', 'compensated')`) lists
  `R148 | stuck | RoomWithdrawn | refund r-R148 refused: the card is closed`. Nora is owed 240, and a person has to
  pay it some other way.

In Laravel "the app starts" is `php artisan hotel:recover && php artisan serve --port=5080`: recovery runs before
the server takes a single request.
