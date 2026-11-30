<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Hotel\Reservations\Internal\PostgresIdempotencyStore;
use Illuminate\Console\Command;

/**
 * P11 · The cleanup job ADR-005 promises: delete idempotency keys older than 24 hours.
 * 24 hours is far longer than any client keeps retrying. Delete keys too early and a late retry becomes a
 * NEW booking (or a 409 for the guest's own room) - so do not shorten it to save space.
 * Scheduled daily in routes/console.php; run it by hand with: php artisan hotel:forget-keys
 */
final class HotelForgetKeys extends Command
{
    protected $signature = 'hotel:forget-keys {--hours=24 : keep keys younger than this}';

    protected $description = 'P11: delete idempotency keys older than 24 hours';

    public function handle(): int
    {
        $hours = max(1, (int) $this->option('hours'));
        $deleted = PostgresIdempotencyStore::deleteOlderThan($hours);
        $this->line("Deleted {$deleted} idempotency key(s) older than {$hours} hours.");

        return self::SUCCESS;
    }
}
