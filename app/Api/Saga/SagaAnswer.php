<?php

declare(strict_types=1);

namespace App\Api\Saga;

use App\Hotel\Reservations\BookingOutcome;

/** What a booking request - or a repeat with the same key - is told. */
final readonly class SagaAnswer
{
    public function __construct(
        public ?string $reservationId = null,
        public ?SagaOutcome $outcome = null,
        public bool $inProgress = false,
        public bool $keyReused = false,
        public ?BookingOutcome $refused = null, // refused before anything was written: Unavailable or InvalidDates
    ) {
    }

    public static function of(?SagaRun $run, ?string $reservationId): self
    {
        if ($run === null) {
            return new self($reservationId, SagaOutcome::Booked); // a key from before the saga: P11's answer
        }

        return $run->outcome === null ? new self($reservationId, inProgress: true) : new self($reservationId, $run->outcome);
    }
}
