<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Rooms\Room;
use Illuminate\Database\Eloquent\Casts\Attribute;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

/**
 * A reservation knows its own status and dates.
 * Cancelling changes the status; nothing is deleted.
 */
class Reservation extends Model
{
    private const CODE_PREFIX = 'R';

    private const FIRST_NUMBER = 101;

    protected $fillable = ['guest_id', 'room_id', 'check_in', 'check_out', 'status', 'special_request', 'version'];

    protected function casts(): array
    {
        return [
            'check_in' => 'date',
            'check_out' => 'date',
            'status' => ReservationStatus::class,
            'version' => 'array', // P12c Step 5: one counter per machine, {"A": 1}
        ];
    }

    /**
     * Builds a new reservation - Confirmed (the demo and the race tools) or Pending (P12c: the saga's
     * first step). It is not saved yet. The guest and the room are kept on it, so the confirmation can be
     * written without asking the database again.
     */
    public static function place(Guest $guest, Room $room, DateRange $stay, ReservationStatus $status = ReservationStatus::Confirmed): self
    {
        return (new self([
            'guest_id' => $guest->getKey(),
            'room_id' => $room->getKey(),
            'check_in' => $stay->checkIn->toDateString(),
            'check_out' => $stay->checkOut->toDateString(),
            'status' => $status,
        ]))->setRelation('guest', $guest)->setRelation('room', $room);
    }

    /** "R101" -> 1, "R102" -> 2. Returns null when the text is not a reservation code. */
    public static function idFromCode(string $code): ?int
    {
        if (preg_match('/^' . self::CODE_PREFIX . '(\d+)$/i', trim($code), $matches) !== 1) {
            return null;
        }

        $id = (int) $matches[1] - (self::FIRST_NUMBER - 1);

        return $id >= 1 ? $id : null;
    }

    /** The public id: R101 for the first reservation, R102 for the second, and so on. */
    protected function code(): Attribute
    {
        return Attribute::get(
            fn (): string => self::CODE_PREFIX . (self::FIRST_NUMBER - 1 + (int) $this->getKey())
        );
    }

    public function stay(): DateRange
    {
        return new DateRange($this->check_in, $this->check_out);
    }

    /**
     * Blocks a request when it holds the same room and shares a night. P12c: Pending holds the room too -
     * the semantic lock. The database does not know what it means, so every "is this room free?" counts it.
     */
    public function blocks(Room $room, DateRange $stay): bool
    {
        return in_array($this->status, [ReservationStatus::Pending, ReservationStatus::Confirmed], true)
            && (int) $this->room_id === (int) $room->getKey()
            && $this->stay()->overlaps($stay);
    }

    /** The guest's own cancel: only a Confirmed reservation. The caller saves it. */
    public function cancel(): bool
    {
        if ($this->status !== ReservationStatus::Confirmed) {
            return false;
        }

        $this->status = ReservationStatus::Cancelled;

        return true;
    }

    /** P12c: the saga's last step. Only a held (Pending) reservation can be confirmed. */
    public function confirm(): bool
    {
        if ($this->status !== ReservationStatus::Pending) {
            return false;
        }

        $this->status = ReservationStatus::Confirmed;

        return true;
    }

    /** P12c: the saga decided "not booked", so the held room is let go. */
    public function release(): bool
    {
        if ($this->status !== ReservationStatus::Pending) {
            return false;
        }

        $this->status = ReservationStatus::Cancelled;

        return true;
    }

    public function guest(): BelongsTo
    {
        return $this->belongsTo(Guest::class);
    }

    public function room(): BelongsTo
    {
        return $this->belongsTo(Room::class);
    }
}
