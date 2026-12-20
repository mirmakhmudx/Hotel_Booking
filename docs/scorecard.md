# Scorecard: what to take out of the hotel app

Plan for next month (an assumption, the hotel's, not a measurement): 4 email changes, 1 booking-rule change.

`+` the choice helps the scenario, `0` it changes nothing, `−` it makes it worse. S1-S6 are P05's scenarios
in docs/quality-scenarios.md; S7 was added in P13. S3 uses the two failures in service-boundaries.md.

| Scenario | Stay one app | Take Payments out | Take Notifications out |
|---|---|---|---|
| S1 · Performance | 0 Search runs in the API and the cache; nothing here moves. | 0 Search touches neither payments nor emails. | 0 Search touches neither payments nor emails. |
| S2 · Data integrity | 0 The exclusion constraint stays in the hotel database. | 0 The exclusion constraint stays in the hotel database. | 0 The outbox still commits with the reservation; only the reader of the note moves. |
| S3 · Availability | 0 The broker test showed an email already cannot stop a booking (R149: 201 with the broker down); in Laravel the email loop is even a separate process. | − A booking would wait on one more program: the payments service, then the card company (R150 shows a call drags the far side into the booking's failure domain). | + A bad email release can no longer take the booking deploy with it; the booking still waits on nothing new. |
| S4 · Security | 0 One program to protect. | − One more program on the network to protect - and it handles money. | − One more program and database; it holds guests' email addresses, which now travel in the note. |
| S5 · Modifiability | 0 SMS is one new sender class, as in P04. | 0 SMS confirmations do not touch payments. | + SMS is added inside the notification service alone, released by its own team. |
| S6 · Sustainability | + One program, one database: nothing extra running all day. | − One more program running all day for one call per booking. | − One more program and one more database running all day, for about 4 releases a month. |
| S7 · Release | − 4 of the 5 booking-app restarts a month are for emails. | − Email changes still restart the booking app: Payments is not what changes weekly. | + An email change restarts only the notification service: 1 booking-app restart a month instead of 5. |

| Cost (counted from the plan) | Stay one app | Take Payments out | Take Notifications out |
|---|---|---|---|
| Restarts of the booking app a month | 5 | 5 | 1 |
| Programs to start, update and watch | 1 code base (2 processes: `serve` and `hotel:outbox`) | 2 | 2 |
| Hotel databases to run and back up | 1 | 1 or 2 | 2 |
| Programs a booking waits on | 2: hotel database, card company | 3: + the payments service | 2: unchanged |
| New contracts between the hotel's own programs, each with its own tests | 0 | 1: charge and refund | 1: the note |

The counts were checked against this app: the booking waits on `hotel_booking` and `hotel_payments`
(the saga's `charge` call), and on nothing else - the broker, the cache's version bump and the email are
not on the path a guest waits for. If the plan changes to about 1 email change a month, the first row
becomes 2 / 2 / 1 and S7's `+` is worth almost nothing.

Winner: take Notifications out - it wins on S7 (release, 5 → 1 booking-app restarts a month), S3 and S5,
and pays for it on S4 and S6. Payments loses on S3, S4, S6 and S7 and gains nothing.
