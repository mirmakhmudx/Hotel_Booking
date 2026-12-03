<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal;

use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\KeyClaim;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;

/**
 * Keeps idempotency keys in PostgreSQL, on the SAME connection as the reservations - the one holding
 * the request's transaction (HotelApiController opens it), which puts the key and the booking in one
 * transaction.
 */
final class PostgresIdempotencyStore implements IdempotencyStore
{
    /** PostgreSQL's SQLSTATE for "this row already exists". It is the signal that this is a retry. */
    public const UNIQUE_VIOLATION = '23505';

    public function claim(string $key, string $requestHash): KeyClaim
    {
        // A SAVEPOINT, so a refused INSERT rolls back only this statement. Without it PostgreSQL would
        // abort the request's whole transaction, and the SELECT below could not run.
        DB::statement('SAVEPOINT claim_key');

        try {
            DB::insert('INSERT INTO idempotency_keys (key, request_hash) VALUES (?, ?)', [$key, $requestHash]);
        } catch (QueryException $failure) {
            if ((string) $failure->getCode() !== self::UNIQUE_VIOLATION) {
                throw $failure; // anything else is a real fault, not a retry
            }

            DB::statement('ROLLBACK TO SAVEPOINT claim_key');
            $stored = DB::selectOne('SELECT request_hash, reservation_id FROM idempotency_keys WHERE key = ?', [$key]);

            return KeyClaim::seenBefore((string) $stored->request_hash, $stored->reservation_id);
        }

        DB::statement('RELEASE SAVEPOINT claim_key');

        return KeyClaim::claimed();
    }

    public function complete(string $key, string $reservationCode): void
    {
        DB::update('UPDATE idempotency_keys SET reservation_id = ? WHERE key = ?', [$reservationCode, $key]);
    }

    public function releaseFor(string $reservationCode): void
    {
        DB::delete('DELETE FROM idempotency_keys WHERE reservation_id = ?', [$reservationCode]);
    }

    public function release(string $key): void
    {
        DB::delete('DELETE FROM idempotency_keys WHERE key = ?', [$key]);
    }

    /** Keys older than this may be deleted (docs/adr-005-idempotent-booking.md). */
    public static function deleteOlderThan(int $hours = 24): int
    {
        return DB::delete("DELETE FROM idempotency_keys WHERE created_at < now() - make_interval(hours => ?)", [$hours]);
    }
}
