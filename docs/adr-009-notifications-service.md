# ADR-009: Notifications becomes its own service; everything else stays in one app

## Status
Accepted (P13). Builds on ADR-008. Prepared in P14 (a clean module), built in P17.

## Context
- The marketing team plans to change the confirmation email every week; the booking rules change about
  once a month. Both are the hotel's plan, not measurements (docs/scorecard.md).
- The email service already gets everything it needs from one event: the note on the broker (P12c). It
  reads nothing else of the booking's, and writes one table, `emails`, which lives in the booking team's
  database `hotel_booking`.
- In Laravel the relay and the email service already run as their own process, `php artisan hotel:outbox`.
  But they are the same code base and the same deploy as the API: every email change is a release of the
  whole app - 5 restarts of the booking API a month, 4 of them for emails.
- An event keeps the far side out of the booking's failure domain: with the broker stopped, R149 was booked
  `201` in 0.29 s and note 9006 went out after the broker came back (service-boundaries.md).
- Payments is a call the booking waits on: with the card company stopped, R150 failed with
  `503 DepositUnconfirmed` and needed `hotel:recover` to void c-R150. Its rules change rarely.

## Decision
Take Notifications out of the app as its own program, the notification service, with its own database for
`emails`. It keeps reading the note from the broker. The outbox and the relay stay with the booking: they
must commit with the reservation.

Rooms, Reservations and Payments stay in one app.

## Consequences
- An email change is released without restarting the booking API: 1 booking-app restart a month instead of
  5 (counted from the plan).
- A bad email release no longer goes out with the booking code (S3), and SMS can be added inside the
  notification service alone (S5).
- Worse: one more program and one more database to run, update, back up and watch (S6), and one more thing
  on the network that holds guests' email addresses (S4).
- The note's fields - reservation id, guest email, room, dates - become a contract between two teams.
  Renaming one needs both teams, and a contract test checks the note on every release.
- The notification service can no longer join `emails` with `reservations` or `guests`: anything it needs
  about a booking must travel in the note.

## Rejected
- Taking Payments out: one more program on a path the booking waits for (S3 worse, as R150 showed), with no
  release benefit, because its rules change rarely.
- Every module its own service: four programs and four databases to buy independent releases nobody has
  asked for; the confirm step, which checks the room is in service in the same transaction as the
  reservation, would become a call.
- Staying one app: 4 of every 5 booking-app releases would be for emails, and each needs both teams to
  agree on the day.

## What would change our mind
- Email changes drop to about once a month: booking-app restarts become 2 (stay) against 1 (split), the
  release benefit is gone - stay one app.
- One developer runs everything: a second program and database cost more than they save.
- The card company, or the way deposits work, starts changing every week: score Payments again.
