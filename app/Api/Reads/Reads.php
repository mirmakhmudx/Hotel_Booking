<?php

declare(strict_types=1);

namespace App\Api\Reads;

use App\Hotel\Reservations\BookingService;
use Closure;

/**
 * P12: runs one read on the database it is asked for. No transaction, nothing to save.
 * The service provider decides what the two databases are; the tests can give it a replica that is behind.
 */
interface Reads
{
    /** @param  Closure(BookingService): mixed  $work */
    public function run(ReadFrom $wanted, Closure $work): ReadAnswer;
}
