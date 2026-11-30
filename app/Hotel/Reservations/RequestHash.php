<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/**
 * P11 · The fingerprint a stored Idempotency-Key is compared on: md5 of
 * guestName|guestEmail|room|checkIn|checkOut, in that order.
 *
 * Nothing that changes between attempts (a time, an attempt counter, a trace id) is in it: otherwise
 * every retry would look like a different request and be refused with 422. md5 is for catching a
 * client's mistake, not for security.
 */
final class RequestHash
{
    public static function of(string $guestName, string $guestEmail, string $room, string $checkIn, string $checkOut): string
    {
        return md5(implode('|', [$guestName, $guestEmail, $room, $checkIn, $checkOut]));
    }
}
