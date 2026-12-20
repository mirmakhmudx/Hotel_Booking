# Notifications as a clean module (P14)

ADR-009 takes Notifications out of the app one day (P17). Before it can leave, nothing else may reach into
it. Every answer the guest gets stays as P12c left it: the same HTTP answers, the same 107 checks, plus the
2 table rules - 109 green.

## Reaches into Notifications

Found with two searches in PhpStorm (Find in Files, regex and match case on): `(FROM|INTO|UPDATE|JOIN) [a-z_.]+`
in `app/Hotel/Notifications`, then `Notifications` everywhere outside it. This is the code as P13 left it.

| Code | What it touches | Whose table | Why it matters |
|---|---|---|---|
| `Notifications/Internal/Outbox/OutboxNotificationSender.php` | `INSERT INTO outbox` | The booking's | Runs inside the booking's transaction. Notifications cannot leave with it. |
| `Notifications/Internal/Outbox/PostgresOutbox.php` (+ `OutboxRelay`, `OutboxTable`) | `SELECT ... FROM outbox ... FOR UPDATE SKIP LOCKED`, `UPDATE outbox SET sent` | The booking's | The relay. It reads the booking's rows and marks them sent. |
| `Notifications/Internal/Outbox/PostgresEmailLog.php` | `INSERT INTO emails` | Notifications' | Fine. But `emails` sat in the `public` schema next to `reservations`, so anyone could join it. |
| `Notifications/Internal/Outbox/RedisStreamBroker.php`, `Publisher.php`, `Delivery.php` | the broker | none | Both sides use it: the relay publishes, the email service reads. It belongs to neither. |
| `app/Providers/HotelServiceProvider.php` | names `OutboxNotificationSender` | none | Fine. The provider is Laravel's wiring - the sheet's "main". |
| `app/Console/Commands/HotelOutbox.php` | names the relay, the email service and the broker | none | Fine. It only runs them, as `php artisan hotel:outbox`. |

Two reaches are real: the outbox writer and the relay sat in Notifications, but they work on the booking's
table `outbox`. And `emails` had no wall around it.

## What moved

Moved with `git mv`, so the history follows each file; only namespaces and `use` lines changed.

| Piece | From | To | Why |
|---|---|---|---|
| The outbox writer (`OutboxNotificationSender`) | `Notifications/Internal/Outbox` | `Reservations/Internal/Outbox` | It writes in the booking's transaction (ADR-009). |
| The relay (`OutboxRelay`, `OutboxTable`, `PostgresOutbox`) | `Notifications/Internal/Outbox` | `Reservations/Internal/Outbox` | It reads and marks the booking's outbox rows. |
| The broker client (`RedisStreamBroker`, `Publisher`, `Delivery`) | `Notifications/Internal/Outbox` | `app/Broker`, shared, outside the modules | The relay publishes through it and the email service reads through it. |
| The note (`Note`) | `Notifications/Internal/Outbox` | `app/Hotel/Notifications/Note.php`, the public contract | It is what Notifications accepts from the booking. |
| The email service (`EmailService`, `EmailLog`, `PostgresEmailLog`) | `Notifications/Internal/Outbox` | `Notifications/Internal/Email` | It stays in Notifications; the folder is named for what it does now. |

After the move: 107 green, as before. Booked live: Omar R8, 1-3 Dec 2030 → `201 R151`, and `hotel:outbox`
printed "Email for R151 sent (note 9007)."

## The table moved into its own schema

`db/move-emails.sql` (BEGIN; CREATE SCHEMA notifications; ALTER TABLE emails SET SCHEMA notifications;
COMMIT) was run on the running database with psql: `BEGIN / CREATE SCHEMA / ALTER TABLE / COMMIT`.
`\dt notifications.*` lists `emails`; its 6 rows (notes up to 9006) moved with it, and
`to_regclass('public.emails')` is empty: plain `emails` no longer exists. R151's note 9007 was then written
to `notifications.emails` by the email service's new SQL.

Laravel has no `db/init.sql`: the migration `2026_12_20_000008_p14_notifications_schema` does the same move
for a fresh database, and does nothing where move-emails.sql was already run by hand. It also survives
`migrate:fresh` (the tests' RefreshDatabase), which empties only the `public` schema.

## The rules the build checks

`tests/Unit/TableOwnershipTest.php`:

| Rule | What the test reads | What breaks it |
|---|---|---|
| Only Notifications touches `notifications.emails` | Every `.php` file under `app/` outside `app/Hotel/Notifications` | A query on `emails` from Reservations, Payments, Rooms, the API or a command |
| Notifications touches only its own schema | Every `.php` file under `app/Hotel/Notifications` | A query on `reservations`, `outbox` or any other table from Notifications |

`app/Providers` and the tests are not read. The providers only wire the modules together, and a test may look
anywhere. The migrations are not read either: they build the database, like the sheet's init.sql.

I added `// SELECT 1 FROM notifications.emails` to the end of
`app/Hotel/Reservations/Internal/Outbox/OutboxRelay.php`. `php artisan test` failed with
"Only Notifications may touch notifications.emails" and
`app/Hotel/Reservations/Internal/Outbox/OutboxRelay.php touches notifications.emails`. I deleted the line and
the checks were green again: 109. The second rule was broken the same way once, with `// SELECT id FROM outbox`
in `PostgresEmailLog.php`: "Notifications may touch only tables in the notifications schema" -
`app/Hotel/Notifications/Internal/Email/PostgresEmailLog.php touches outbox`.

## What P17 can now do

Notifications reaches nothing of the booking's, and nothing reaches its table: it receives only a `Note`
from the broker. Taking it out means moving `notifications.emails` to its own database and running the email
service as its own program - today the email half of `php artisan hotel:outbox`, which still starts the
relay too and will have to be split in two. Nothing in Reservations, Rooms or Payments has to change.
