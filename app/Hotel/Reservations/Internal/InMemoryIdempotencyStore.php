<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal;

use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\KeyClaim;

/**
 * Keeps idempotency keys in an array, the way InMemoryReservationStore keeps reservations in a list.
 * The unit tests use it; the app uses PostgresIdempotencyStore.
 *
 * The array is the whole table here, and that is this store's version of the primary key: PHP runs
 * one request at a time in this process, and nothing between the check and the write in claim() can
 * let another request in.
 */
final class InMemoryIdempotencyStore implements IdempotencyStore
{
    /** @var array<string, array{hash: string, code: ?string}> */
    private array $keys = [];

    public function claim(string $key, string $requestHash): KeyClaim
    {
        if (isset($this->keys[$key])) {
            return KeyClaim::seenBefore($this->keys[$key]['hash'], $this->keys[$key]['code']);
        }

        $this->keys[$key] = ['hash' => $requestHash, 'code' => null];

        return KeyClaim::claimed();
    }

    public function complete(string $key, string $reservationCode): void
    {
        $this->keys[$key]['code'] = $reservationCode;
    }

    /** In PostgreSQL the rolled-back transaction does this as well; here it is explicit. */
    public function releaseFor(string $reservationCode): void
    {
        $this->keys = array_filter($this->keys, static fn (array $row): bool => $row['code'] !== $reservationCode);
    }

    public function release(string $key): void
    {
        unset($this->keys[$key]);
    }

    public function count(): int
    {
        return count($this->keys);
    }
}
