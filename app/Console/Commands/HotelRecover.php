<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Api\Saga\BookingSaga;
use Illuminate\Console\Command;

/**
 * P12c Step 4: before the app takes a single request, every booking a crash left halfway is carried on
 * from what saga_runs says - the same code a request runs, so a resumed charge is the same charge, with
 * the same request id. Start the app with: php artisan hotel:recover && php artisan serve --port=5080
 */
final class HotelRecover extends Command
{
    protected $signature = 'hotel:recover';

    protected $description = 'P12c: drive every unfinished saga run on from its state (run it before the app starts)';

    public function handle(BookingSaga $saga): int
    {
        $resumed = $saga->resumeUnfinished();

        foreach ($resumed as [$reservationId, $found, $ended]) {
            $this->line("Recovery: {$reservationId} was {$found}, now {$ended}.");
        }

        if ($resumed === []) {
            $this->line('Recovery: nothing unfinished.');
        }

        return self::SUCCESS;
    }
}
