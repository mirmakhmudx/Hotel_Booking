<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/**
 * P11 · The store of idempotency keys.
 *
 * It lives in the Reservations module, next to the reservations themselves, for one reason: the key
 * and the booking must be written in the SAME transaction, and two modules with two connections
 * cannot promise that. The key records which booking request produced which reservation, so this is
 * Reservations' data.
 */
interface IdempotencyStore
{
    /**
     * Try to claim the key. The key is the primary key of its table, so a second claim collides in the
     * database rather than in application code - which is also what makes two SIMULTANEOUS attempts
     * safe: the second waits for the first transaction to finish before it finds out.
     */
    public function claim(string $key, string $requestHash): KeyClaim;

    /** The booking succeeded: record which reservation (R101) this key produced. */
    public function complete(string $key, string $reservationCode): void;

    /**
     * The booking was refused, so the key must not stay behind: a later attempt has to be free to try
     * again. A rolled-back transaction also undoes the claim; this is the orderly case, where nothing
     * crashed and the server simply answered 409.
     */
    public function release(string $key): void;

    /**
     * P12c · The saga decided "not booked" for this reservation (R102): free the key that produced it, in
     * the same transaction, so the same request with the same key later is a new attempt (P11's rule).
     */
    public function releaseFor(string $reservationCode): void;
}
