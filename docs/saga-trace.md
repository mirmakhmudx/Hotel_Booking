# The booking as a saga

## Step 3: hold, charge, confirm

| Booking | What happened | saga_runs | Card company |
|---|---|---|---|
| R101, Maya, R7 | 201 | done, Booked | c-R101 charge 240.00 |
| R104, Ali, R7 (1-3 December) | 402: 100 on his card | compensated, DepositDeclined | c-R104 declined 0.00 |

Ali's reservation is Cancelled, written in the same transaction as the decision - the room did not wait.
Maya went from 500 to 20 after three bookings in Steps 1-3; Ali still has 100.

## Step 4: a later step refused

- Nora booked R8, 20-22 November, with `HOTEL_CRASH_AFTER_CHARGE=1 php artisan serve --port=5080 --no-reload`.
  The card company took 240 under c-R105 and the app died: curl `(52) Empty reply from server`, the run at
  room_reserved, R105 Pending.
- While the app was down, R105 held R8: an overlapping booking (21-23 November) typed in psql was refused by
  reservations_no_double_booking - Pending holds the room, with no app running at all.
- R8 out of service (`UPDATE rooms SET in_service = false`), Nora's card closed (`UPDATE accounts SET closed = true`),
  then `php artisan hotel:recover`: `Recovery: R105 was room_reserved, now stuck.` The charge was asked again under
  c-R105 and answered from the card company's record - still one charge row. R105 was Cancelled; the refund r-R105
  was refused because the card is closed.
- The in-tray (`SELECT * FROM saga_runs WHERE state NOT IN ('done', 'compensated')`) lists R105 with the note
  "refund r-R105 refused: the card is closed". Nora is owed 240, and a person has to pay it some other way.

In Laravel "the app starts" is `php artisan hotel:recover && php artisan serve --port=5080`: recovery runs before
the server takes a single request.
