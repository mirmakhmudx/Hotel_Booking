<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * P11 Step 2 · One row per booking attempt a client has claimed.
 *
 * key is the PRIMARY KEY, so a second request carrying it collides here (23505) rather than booking
 * again - and a second request arriving while the first is still working waits for it.
 * reservation_id is the code the client was given (R101), empty until the booking is made.
 * created_at lets old keys be deleted (kept 24 hours: see docs/adr-005-idempotent-booking.md).
 */
return new class extends Migration
{
    public function up(): void
    {
        DB::statement(<<<'SQL'
            CREATE TABLE idempotency_keys (
                key            text PRIMARY KEY,
                request_hash   text NOT NULL,
                reservation_id text,
                created_at     timestamptz NOT NULL DEFAULT now()
            )
            SQL);
    }

    public function down(): void
    {
        DB::statement('DROP TABLE IF EXISTS idempotency_keys');
    }
};
