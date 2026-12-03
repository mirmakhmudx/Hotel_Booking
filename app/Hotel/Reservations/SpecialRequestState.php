<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/** P12c Step 5: what is stored for one reservation's special request. */
final readonly class SpecialRequestState
{
    /** @param  array<string, int>  $version */
    public function __construct(
        public ReservationStatus $status,
        public ?string $text,
        public array $version,
    ) {
    }
}
