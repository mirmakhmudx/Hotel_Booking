<?php

declare(strict_types=1);

namespace App\Api\Saga;

/** P12c: one row of saga_runs - how far one booking got. */
final readonly class SagaRun
{
    // The states a booking that goes well passes through, in order...
    public const ROOM_RESERVED = 'room_reserved';

    public const CHARGED = 'charged';

    public const DONE = 'done';

    // ...and the ones a booking that was not made ends in. These describe only the money: the room was
    // let go in the transaction that decided "not booked".
    public const COMPENSATING = 'compensating';

    public const COMPENSATED = 'compensated';

    public const STUCK = 'stuck';

    public const UNFINISHED = [self::ROOM_RESERVED, self::CHARGED, self::COMPENSATING];

    public function __construct(
        public string $reservationId,
        public string $state,
        public string $guestEmail,
        public int $amountCents,
        public string $chargeRequest,
        public ?string $refundRequest = null,
        public ?SagaOutcome $outcome = null,
        public ?string $note = null,
    ) {
    }

    /** @param  array<string, mixed>  $changes */
    public function with(array $changes): self
    {
        return new self(...array_merge(get_object_vars($this), $changes));
    }
}
