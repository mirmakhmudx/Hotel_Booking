<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;

/** Where reservations are kept. BookingService depends on this interface, not on the database. */
interface ReservationStore
{
    public function count(): int;

    public function hasOverlap(Room $room, DateRange $stay): bool;

    public function save(Reservation $reservation): void;

    public function find(string $code): ?Reservation;

    public function countConfirmed(Room $room, DateRange $stay): int;

    /**
     * P09 · Check that no Confirmed booking shares a night AND save, as one safe step.
     * Returns true when the reservation was saved, false when a night was already taken.
     * The pause is the "slow step" between the check and the save (zero in normal runs).
     */
    public function placeIfFree(Reservation $reservation, ConcurrencyStrategy $strategy, Pause $pause): bool;

    /**
     * P12c Step 5 · The special request and its version, locked until the transaction ends (FOR UPDATE):
     * two edits of one booking at the same moment are compared one after the other, each against what
     * the other left - never both against the same old version. Null when there is no such reservation.
     */
    public function lockSpecialRequest(string $code): ?SpecialRequestState;

    /** @param  array<string, int>  $version */
    public function writeSpecialRequest(string $code, ?string $text, array $version): void;

    /**
     * Keeps both sides of a clash for the front desk. The same clash sent twice is still one clash.
     *
     * @param  array<string, int>  $otherVersion
     */
    public function keepClash(string $code, SpecialRequestState $kept, ?string $otherText, array $otherVersion): void;
}
