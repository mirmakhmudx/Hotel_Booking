<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/**
 * P11 · What the server found when it tried to claim an Idempotency-Key.
 *
 *   claimed = true     nobody had used this key: this is a new request, so do the work
 *   claimed = false    the key is already there, with the hash and the answer stored under it
 */
final readonly class KeyClaim
{
    public function __construct(
        public bool $claimed,
        public ?string $storedHash = null,
        public ?string $storedReservationCode = null,
    ) {
    }

    public static function claimed(): self
    {
        return new self(true);
    }

    public static function seenBefore(string $storedHash, ?string $storedReservationCode): self
    {
        return new self(false, $storedHash, $storedReservationCode);
    }
}
