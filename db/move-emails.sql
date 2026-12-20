-- P14 Step 3: Notifications gets its own schema, and its table moves into it.
-- ALTER TABLE ... SET SCHEMA moves the table with its rows, its primary key and its index.
-- Run it once, on a database that P12c or P13 left. In Laravel the migration
-- 2026_12_20_000008_p14_notifications_schema does the same (php artisan migrate), and a fresh database
-- gets it from the migrations.
BEGIN;
CREATE SCHEMA notifications;
ALTER TABLE emails SET SCHEMA notifications;
COMMIT;
