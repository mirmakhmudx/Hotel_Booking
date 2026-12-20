<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * P14 Step 3: Notifications gets its own schema, and its table moves into it - the same statement as
 * db/move-emails.sql. ALTER TABLE ... SET SCHEMA moves the table with its rows, its primary key and its
 * index; it copies nothing. From here on the table is notifications.emails, and plain "emails" is gone.
 *
 * Laravel has no db/init.sql: a fresh database is built by these migrations, so this one is what the sheet's
 * init.sql change does for a new database, and what move-emails.sql does for an old one.
 */
return new class extends Migration
{
    public function up(): void
    {
        DB::unprepared(<<<'SQL'
            CREATE SCHEMA IF NOT EXISTS notifications;

            -- Both tables exist only after migrate:fresh or db:wipe, which empty the public schema and leave
            -- every other schema alone: the copy in notifications then belongs to the wiped database.
            -- Only public.emails: the normal move.
            -- Only notifications.emails: db/move-emails.sql was already run by hand - nothing left to do.
            DO $$
            BEGIN
                IF to_regclass('public.emails') IS NOT NULL THEN
                    IF to_regclass('notifications.emails') IS NOT NULL THEN
                        DROP TABLE notifications.emails;
                    END IF;
                    ALTER TABLE public.emails SET SCHEMA notifications;
                END IF;
            END $$;
        SQL);
    }

    public function down(): void
    {
        DB::unprepared(<<<'SQL'
            ALTER TABLE notifications.emails SET SCHEMA public;
            DROP SCHEMA IF EXISTS notifications;
        SQL);
    }
};
