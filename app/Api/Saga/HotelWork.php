<?php

declare(strict_types=1);

namespace App\Api\Saga;

use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\IdempotencyStore;

/** P12c: what one hotel transaction can touch - the reservations, the keys and saga_runs, in one database. */
final readonly class HotelWork
{
    public function __construct(
        public BookingService $service,
        public IdempotencyStore $keys,
        public SagaLog $runs,
    ) {
    }
}
