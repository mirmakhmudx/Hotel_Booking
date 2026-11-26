<?php

declare(strict_types=1);

namespace App\Api;

use App\Hotel\Rooms\Room;
use Illuminate\Support\Collection;

/**
 * The cache for the free-room search (P08): cache-aside, with a TTL and a version.
 * PostgreSQL is the source of truth. The cache keeps copies of search answers for 30 seconds:
 * the free rooms of one stay with their types, such as "R7:Standard,R8:Deluxe", so a hit needs no database
 * question at all. Booking and cancelling never read the cache.
 */
final class AvailabilityCache
{
    public const TTL_SECONDS = 30;

    public const VERSION_KEY = 'availability:version';

    public function __construct(private readonly KeyValueStore $store)
    {
    }

    /** The version is part of the key, so raising it makes every older copy unreachable. */
    public function key(string $checkIn, string $checkOut): string
    {
        $version = $this->store->get(self::VERSION_KEY) ?? '0';

        return 'availability:v' . $version . ':' . $checkIn . ':' . $checkOut;
    }

    public function get(string $key): ?string
    {
        return $this->store->get($key);
    }

    public function set(string $key, string $roomNumbers): void
    {
        $this->store->set($key, $roomNumbers, self::TTL_SECONDS);
    }

    /** @param iterable<Room> $rooms  ->  "R7:Standard,R8:Deluxe" (sorted by number; "" when no room is free) */
    public static function encodeRooms(iterable $rooms): string
    {
        $entries = [];

        foreach ($rooms as $room) {
            $entries[(string) $room->number] = $room->number . ':' . $room->type;
        }

        ksort($entries, SORT_STRING);

        return implode(',', $entries);
    }

    /**
     * "R7:Standard,R8:Deluxe" -> the rooms, as values only (they are not read from the database).
     * Null for a miss, and also for a copy in the old format ("R7,R8", before the types were kept):
     * the caller then asks PostgreSQL and writes a new copy.
     *
     * @return Collection<int, Room>|null
     */
    public static function decodeRooms(?string $copy): ?Collection
    {
        if ($copy === null) {
            return null;
        }

        $rooms = new Collection();

        foreach ($copy === '' ? [] : explode(',', $copy) as $entry) {
            $parts = explode(':', $entry, 2);

            if (count($parts) !== 2) {
                return null; // old format: treat as a miss
            }

            $rooms->push(new Room(['number' => $parts[0], 'type' => $parts[1]]));
        }

        return $rooms;
    }

    /** A booking or a cancellation changed what is free: every cached search is now out of date. */
    public function invalidate(): void
    {
        $this->store->increment(self::VERSION_KEY);
    }
}
