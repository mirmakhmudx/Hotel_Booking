<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * P12c: the outbox and the email service's record (Step 2), the front desk's flag, Pending and the saga's
 * own record (Step 3), and the special request with its version vector and the clashes table (Step 5).
 */
return new class extends Migration
{
    public function up(): void
    {
        DB::unprepared(<<<'SQL'
            -- Step 2: "somebody must be told", written in the booking's own transaction.
            CREATE TABLE outbox (
                id             bigint      GENERATED ALWAYS AS IDENTITY (START WITH 9001) PRIMARY KEY,
                event          text        NOT NULL,
                reservation_id text        NOT NULL,
                payload        jsonb       NOT NULL,
                sent           boolean     NOT NULL DEFAULT false,
                created_at     timestamptz NOT NULL DEFAULT now(),
                UNIQUE (reservation_id, event)
            );

            -- Step 2: every note the email service has acted on.
            CREATE TABLE emails (
                note_id        bigint      PRIMARY KEY,
                reservation_id text        NOT NULL,
                sent_at        timestamptz NOT NULL DEFAULT now()
            );

            -- Step 3: the front desk's flag.
            ALTER TABLE rooms ADD COLUMN in_service boolean NOT NULL DEFAULT true;

            -- Step 3: Pending holds the room - the overlap rule counts it too.
            ALTER TABLE reservations DROP CONSTRAINT IF EXISTS reservations_no_double_booking;
            ALTER TABLE reservations ADD CONSTRAINT reservations_no_double_booking
                EXCLUDE USING gist (room_id WITH =, daterange(check_in, check_out, '[)') WITH &&)
                WHERE (status IN ('Pending', 'Confirmed'));
            ALTER TABLE reservations ADD CONSTRAINT reservations_status_known
                CHECK (status IN ('Pending', 'Confirmed', 'Cancelled'));

            -- Step 3: how far each booking got.
            CREATE TABLE saga_runs (
                reservation_id text          PRIMARY KEY,
                state          text          NOT NULL CHECK (state IN ('room_reserved', 'charged', 'done',
                                                                       'compensating', 'compensated', 'stuck')),
                guest_email    text          NOT NULL,
                amount         numeric(10,2) NOT NULL,
                charge_request text          NOT NULL,
                refund_request text,
                outcome        text          CHECK (outcome IN ('Booked', 'DepositDeclined', 'RoomWithdrawn', 'DepositUnconfirmed')),
                note           text,
                updated_at     timestamptz   NOT NULL DEFAULT now()
            );

            -- Step 5: what the guest asked for, and one counter per machine that changed it.
            ALTER TABLE reservations ADD COLUMN special_request text CHECK (char_length(special_request) BETWEEN 1 AND 200);
            ALTER TABLE reservations ADD COLUMN version jsonb NOT NULL DEFAULT '{}';

            CREATE TABLE clashes (
                id             bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                reservation_id text        NOT NULL,
                kept_request   text,
                kept_version   jsonb       NOT NULL,
                other_request  text,
                other_version  jsonb       NOT NULL,
                noticed_at     timestamptz NOT NULL DEFAULT now(),
                UNIQUE NULLS NOT DISTINCT (reservation_id, other_version, other_request)
            );
            SQL);
    }

    public function down(): void
    {
        DB::unprepared(<<<'SQL'
            DROP TABLE IF EXISTS clashes, saga_runs, emails, outbox;
            ALTER TABLE reservations DROP COLUMN IF EXISTS version, DROP COLUMN IF EXISTS special_request;
            ALTER TABLE reservations DROP CONSTRAINT IF EXISTS reservations_status_known;
            ALTER TABLE reservations DROP CONSTRAINT IF EXISTS reservations_no_double_booking;
            ALTER TABLE reservations ADD CONSTRAINT reservations_no_double_booking
                EXCLUDE USING gist (room_id WITH =, daterange(check_in, check_out, '[)') WITH &&) WHERE (status = 'Confirmed');
            ALTER TABLE rooms DROP COLUMN IF EXISTS in_service;
            SQL);
    }
};
