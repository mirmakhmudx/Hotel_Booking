<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * P12b Step 1: the coordinator's log, in the hotel database. One row per booking that changed both
 * databases, written in its own transaction before either database is told to finish.
 * "commit" means: finish both. No row means nobody was ever told to commit, so undoing both is safe.
 */
return new class extends Migration
{
    public function up(): void
    {
        DB::statement(<<<'SQL'
            CREATE TABLE decisions (
                reservation_id text        PRIMARY KEY,
                decision       text        NOT NULL CHECK (decision IN ('commit', 'abort')),
                decided_at     timestamptz NOT NULL DEFAULT now()
            )
            SQL);
    }

    public function down(): void
    {
        DB::statement('DROP TABLE IF EXISTS decisions');
    }
};
