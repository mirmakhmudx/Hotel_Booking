<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Rooms\FrontDesk;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Hotel\Support\Pause;
use Illuminate\Database\Eloquent\Collection;
use Throwable;

/**
 * Runs each request in the right order: the sequence and activity diagrams as code.
 * Owns the booking rule. Depends only on interfaces and on the public contracts of Rooms and
 * Notifications; the service provider decides which classes to plug in.
 *
 * P09: the check and the save are no longer two steps here. ReservationStore::placeIfFree() does both
 * as one safe step, using the chosen ConcurrencyStrategy; the database has the last word.
 *
 * P12c: through the API a booking is a saga (App\Api\Saga\BookingSaga) made of this service's three steps -
 * hold (Pending), then, after the card company took the deposit, confirm or release. reserve() is the
 * whole booking at once with no deposit: the demo, the race tools and the service tests use it.
 */
final class BookingService
{
    /** What a booking takes from the guest's card, per night, in cents (P12b). Not given back on a cancel (ADR-007, ADR-008). */
    public const DEPOSIT_PER_NIGHT_CENTS = 12000;

    public function __construct(
        private readonly RoomCatalog $rooms,
        private readonly ReservationStore $store,
        private readonly NotificationSender $notifications,
        private readonly Pause $pause,
        private readonly ConcurrencyStrategy $strategy = ConcurrencyStrategy::RowLock,
        private readonly ?FrontDesk $frontDesk = null, // P12c: null = every room is in service
    ) {
    }

    /**
     * R1 · Search free rooms.
     *
     * @return Collection<int, Room>
     */
    public function findFreeRooms(DateRange $stay): Collection
    {
        return $this->rooms->all()
            ->reject(fn (Room $room): bool => $this->store->hasOverlap($room, $stay))
            ->values();
    }

    /** R2 + R3 + R6 · Book a room: check the dates, check for a clash, save, notify, answer. */
    public function reserve(Guest $guest, Room $room, DateRange $stay): BookingResult
    {
        if (! $stay->isValid()) {
            return BookingResult::invalidDates();
        }

        $reservation = Reservation::place($guest, $room, $stay);

        if (! $this->store->placeIfFree($reservation, $this->strategy, $this->pause)) {
            return BookingResult::unavailable(); // nothing was saved
        }

        // Notifications gets its own message: the five fields it needs, not the Reservation.
        return $this->notify(new Confirmation(
            $reservation->code,
            (string) $guest->email,
            (string) $room->number,
            $stay->checkIn,
            $stay->checkOut,
        ));
    }

    /** P12c · Saga step 1: write the reservation as Pending, which holds the room. Nothing is paid yet. */
    public function hold(Guest $guest, Room $room, DateRange $stay): BookingResult
    {
        if (! $stay->isValid()) {
            return BookingResult::invalidDates();
        }

        if (! $this->inService($room)) {
            return BookingResult::unavailable();
        }

        $reservation = Reservation::place($guest, $room, $stay, ReservationStatus::Pending);

        // P09's strategy still decides how the check and the save are made safe; Pending holds the room
        // for the overlap rule exactly as Confirmed does.
        if (! $this->store->placeIfFree($reservation, $this->strategy, $this->pause)) {
            return BookingResult::unavailable();
        }

        return BookingResult::held($reservation->code);
    }

    /** P12c · Saga step 3, asked first: is the held room still in service? The front desk has the last word. */
    public function canConfirm(string $reservationCode): bool
    {
        $reservation = $this->store->find($reservationCode);

        return $reservation !== null && $this->inService($reservation->room);
    }

    /**
     * P12c · Saga step 3: the reservation is Confirmed, and its confirmation is written in the same
     * transaction - the outbox row. No try here: a note that cannot be written fails the step.
     */
    public function confirm(string $reservationCode): void
    {
        $reservation = $this->store->find($reservationCode);

        if ($reservation === null || ! $reservation->confirm()) {
            throw new \LogicException("There is no held reservation {$reservationCode} to confirm.");
        }

        $this->store->save($reservation);
        $this->notifications->sendConfirmation(new Confirmation(
            $reservation->code,
            (string) $reservation->guest->email,
            (string) $reservation->room->number,
            $reservation->stay()->checkIn,
            $reservation->stay()->checkOut,
        ));
    }

    /** P12c · The saga decided "not booked": the held room is let go. Already let go is fine. */
    public function release(string $reservationCode): void
    {
        $reservation = $this->store->find($reservationCode);

        if ($reservation !== null && $reservation->release()) {
            $this->store->save($reservation);
        }
    }

    /**
     * P12c Step 5 · Compare the version the edit was based on with the stored one, counter by counter.
     *
     * @param  array<string, int>  $basedOn
     */
    public function editSpecialRequest(string $reservationCode, ?string $text, array $basedOn): SpecialRequestEdit
    {
        $current = $this->store->lockSpecialRequest($reservationCode);

        if ($current === null || $current->status !== ReservationStatus::Confirmed) {
            return new SpecialRequestEdit('NotFound');
        }

        if (($basedOn[Versions::MACHINE] ?? 0) > ($current->version[Versions::MACHINE] ?? 0)) {
            return new SpecialRequestEdit('Ahead'); // only this machine counts its own changes
        }

        $comparison = Versions::compare($basedOn, $current->version);

        if ($comparison === Comparison::Same || $comparison === Comparison::Newer) {
            $version = Versions::advance($basedOn, $current->version);
            $this->store->writeSpecialRequest($reservationCode, $text, $version);

            return new SpecialRequestEdit('Applied', $text, $version);
        }

        if ($comparison === Comparison::Older) {
            // The same edit again, after its reply was lost: it is already stored.
            return $current->text === $text
                ? new SpecialRequestEdit('Applied', $current->text, $current->version)
                : new SpecialRequestEdit('Stale');
        }

        $this->store->keepClash($reservationCode, $current, $text, $basedOn);

        return new SpecialRequestEdit('Clash');
    }

    private function inService(Room $room): bool
    {
        return $this->frontDesk === null || $this->frontDesk->inService($room);
    }

    /** P12 · The guest's booking page: one reservation by its code (R101), Confirmed or Cancelled. */
    public function findReservation(string $reservationCode): ?Reservation
    {
        return $this->store->find($reservationCode);
    }

    /** R4 · Cancel: the reservation changes its own status and stays in the store as history. */
    public function cancel(string $reservationCode): bool
    {
        $reservation = $this->store->find($reservationCode);

        if ($reservation === null || ! $reservation->cancel()) {
            return false;
        }

        $this->store->save($reservation);

        return true;
    }

    /** R6: the booking is already saved, so a failed message must not undo or hide it (reserve() only). */
    private function notify(Confirmation $confirmation): BookingResult
    {
        try {
            $this->notifications->sendConfirmation($confirmation);
        } catch (Throwable $failure) {
            report($failure);

            return BookingResult::accepted($confirmation->reservationId, notificationFailed: true);
        }

        return BookingResult::accepted($confirmation->reservationId);
    }
}
