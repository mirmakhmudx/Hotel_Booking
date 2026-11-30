# ADR-005: A booking can be retried safely

- Status: accepted (P11)
- Date: 2026-11-30
- Extends: ADR-003 (the booking rule in the database). Does not replace it.

## Context

A client that does not receive a reply cannot tell whether its booking was made. L06 named the three
cases it cannot tell apart: the request was lost, the server crashed before COMMIT, or the booking
committed and the reply was lost. Only the third leaves a reservation, and nothing the client can see
says which one happened.

Retrying blindly is right in the first two cases and wrong in the third. There, P09's exclusion
constraint refuses the retry with 409 Unavailable, because the room is already booked - by the same
guest. `test_the_same_key_twice_makes_one_booking_and_returns_the_same_id` showed it on the P10 code:
the retry got 409 while the hotel held R7 for Maya. Her phone says she has no room.

## Decision

A client may send an `Idempotency-Key` header with `POST /reservations`. The client makes the key
once, when the guest taps Book, and sends it unchanged on every attempt at that booking.

The server claims the key and makes the booking in ONE database transaction
(`HotelApiController::inOneTransaction()`): insert the key with a hash of the request, book exactly as
before, write the reservation code (R101) next to the key, COMMIT on a 2xx answer and ROLLBACK on any
other. The key is the primary key of `idempotency_keys`, so a repeat collides there with SQLSTATE 23505.

On that collision the server does not book. It compares the stored hash
(md5 of `guestName|guestEmail|room|checkIn|checkOut`):

- the hash matches → 201 with the reservation the key already produced, the same body as the first time;
- the hash differs → 422 `IdempotencyKeyReused`: the key was reused for a different request.

Two requests with the same key at the same moment cannot both book: the second INSERT of the key waits
for the first transaction, then finds the key taken and answers like any retry (tested with two PHP
processes and `HOTEL_SLOW_STEP=0.3`).

A refused booking (409) or a busy room (503) rolls the key back with it, so a later attempt with the
same key is free to try again. A request without the header behaves exactly as in P10.

The repeat answers with the stored reservation code and the status of a successful booking. It does
not replay a stored response: if the reservation was cancelled in between, the repeat still says
Confirmed, and `DELETE /reservations/{id}` (404 once cancelled) is how a client learns the current state.

Clients retry with exponential backoff from 100 ms, doubling to a 3200 ms ceiling, with full jitter,
and stop at the caller's deadline (`App\Api\Retry::withBackoff`). They retry timeouts, connection
failures and 503 - never 400 or 422.

## Consequences

+ A retry after a lost reply gets the booking the first attempt made. The guest is never told her own
  room is taken, and the client never has to work out what happened.
+ The database decides who was first, so it holds with two app instances as well as one.
- It costs a table, one row per keyed booking attempt, and a cleanup job: keys are deleted after
  **24 hours** (`php artisan hotel:forget-keys`, scheduled daily). 24 hours comfortably exceeds how long
  any client keeps retrying. **A key deleted too early turns a late retry back into a new booking**
  (or a 409 for the guest's own room), so do not shorten it to save space.
- A keyed booking holds a transaction from the key INSERT to COMMIT. A second request with the same key
  waits that long; requests with different keys do not wait for each other.
- The confirmation is handed to the queue before COMMIT. If the COMMIT itself failed after that, an email
  could leave for a booking that does not exist. Rare, and the honest fix is the outbox (P17).
- The guarantee covers only what happens inside one database. A future call to a payment provider is
  outside any transaction: the attempt must be recorded before the call and completed after it.
- It does not replace the exclusion constraint. That stops two bookings of one room for the same nights;
  this makes a repeated request get the answer the first one got. Both are needed.

## Rejected

- **Check whether a matching booking already exists before booking.** The check would use the same
  network that just failed, and "a booking like this one" is not well defined when a guest may really
  want two rooms, or the same room twice on different trips.
- **Make the client ask before retrying.** It has nobody to ask: that is the situation that started this.
- **Write the key first and commit it, then book.** If the server dies between the two, the key points at
  a booking that was never made, and every retry is told about a reservation that does not exist.
- **Answer 409 or 200 to a reused key, or book the new room anyway.** The first two hide a client bug;
  the third makes the key mean nothing. 422 tells the developer exactly what is wrong.

## Revisit when

- A booking starts to call something outside PostgreSQL (payments, P17): the key alone no longer covers it.
- Clients are seen retrying for longer than 24 hours, or the key table grows faster than the cleanup.
