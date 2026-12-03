<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;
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
 * P12b: a booking takes a deposit of 120 EUR a night through the Payments contract. No payment service
 * (the demo and the tests written before P12b) means no deposit.
 */
final class BookingService
{
    /** P12b: what a booking takes from the guest's account, per night, in cents. Not given back on a cancel (ADR-007). */
    public const DEPOSIT_PER_NIGHT_CENTS = 12000;

    public function __construct(
        private readonly RoomCatalog $rooms,
        private readonly ReservationStore $store,
        private readonly NotificationSender $notifications,
        private readonly Pause $pause,
        private readonly ConcurrencyStrategy $strategy = ConcurrencyStrategy::RowLock,
        private readonly ?PaymentService $payments = null,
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

        // P12b: the deposit. The sheet takes it before the save; here the reservation's code (R101) comes
        // from the INSERT, so it is taken right after, and a booking whose deposit was not paid is
        // discarded at once. In PostgreSQL both writes sit in open transactions in two databases, and
        // the unit of work in HotelApiController commits them both or neither.
        if ($this->payments !== null) {
            $paid = $this->payments->takeDeposit(
                $reservation->code,
                (string) $guest->email,
                self::DEPOSIT_PER_NIGHT_CENTS * $stay->nights(),
            );

            if ($paid !== PaymentStatus::Paid) {
                $this->store->discard($reservation);

                return $paid === PaymentStatus::Declined
                    ? BookingResult::depositDeclined()
                    : BookingResult::paymentsUnavailable();
            }
        }

        // Notifications gets its own message: the five fields it needs, not the Reservation.
        return $this->confirm(new Confirmation(
            $reservation->code,
            (string) $guest->email,
            (string) $room->number,
            $stay->checkIn,
            $stay->checkOut,
        ));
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

    /** R6: the booking is already saved, so a failed message must not undo or hide it. */
    private function confirm(Confirmation $confirmation): BookingResult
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
