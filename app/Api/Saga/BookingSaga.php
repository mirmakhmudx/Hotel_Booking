<?php

declare(strict_types=1);

namespace App\Api\Saga;

use App\Hotel\Payments\CardCompany;
use App\Hotel\Payments\ChargeStatus;
use App\Hotel\Payments\RefundStatus;
use App\Hotel\Reservations\BookingOutcome;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Rooms\Room;
use Closure;

/**
 * P12c Step 3: the booking as a saga, orchestrated by the app.
 *
 *   1. hold     the reservation as Pending + its run (room_reserved) + its key - one hotel transaction
 *   2. charge   the card company takes the deposit under c-R<n> and commits at once
 *   3. confirm  run to done, Confirmed, and the outbox row - one hotel transaction
 *
 * Each step after the first starts its transaction with the compare-and-set on saga_runs: if another
 * driver moved the run first, the UPDATE changes 0 rows and this driver stops. A later step that is
 * refused is not rolled back: it is made amends for - the room let go, the money refunded.
 */
final class BookingSaga
{
    /** @var Closure(Closure(HotelWork): mixed): mixed */
    private readonly Closure $hotel;

    /** @var Closure(string): void */
    private readonly Closure $afterCharge;

    /** @var Closure(): void */
    private readonly Closure $roomsChanged;

    /**
     * @param  Closure(Closure(HotelWork): mixed): mixed  $hotel  runs one step as one hotel transaction
     * @param  (Closure(string): void)|null  $afterCharge  Step 4's crash switch stops the app here
     * @param  (Closure(): void)|null  $roomsChanged  after every committed step that held or let go of a room (the search cache)
     */
    public function __construct(
        Closure $hotel,
        private readonly CardCompany $card,
        ?Closure $afterCharge = null,
        ?Closure $roomsChanged = null,
    ) {
        $this->hotel = $hotel;
        $this->afterCharge = $afterCharge ?? static function (string $chargeRequest): void {
        };
        $this->roomsChanged = $roomsChanged ?? static function (): void {
        };
    }

    public function book(Guest $guest, Room $room, DateRange $stay, ?string $key = null, string $requestHash = ''): SagaAnswer
    {
        $started = ($this->hotel)(fn (HotelWork $work): SagaRun|SagaAnswer => $this->hold($work, $guest, $room, $stay, $key, $requestHash));

        if ($started instanceof SagaAnswer) {
            return $started;
        }

        ($this->roomsChanged)();
        $this->drive($started);

        return ($this->hotel)(fn (HotelWork $work): SagaAnswer => SagaAnswer::of($work->runs->find($started->reservationId), $started->reservationId));
    }

    /**
     * At start, before the app takes requests: every unfinished run, driven on from its state.
     *
     * @return list<array{0: string, 1: string, 2: string}> (reservation, state it was found in, state it ended in)
     */
    public function resumeUnfinished(): array
    {
        $resumed = [];

        foreach (($this->hotel)(fn (HotelWork $work): array => $work->runs->unfinished()) as $run) {
            $this->drive($run);
            $after = ($this->hotel)(fn (HotelWork $work): ?SagaRun => $work->runs->find($run->reservationId));
            $resumed[] = [$run->reservationId, $run->state, $after?->state ?? '?'];
        }

        return $resumed;
    }

    // ------------------------------------------------------------------ step 1, in the request's transaction

    private function hold(HotelWork $work, Guest $guest, Room $room, DateRange $stay, ?string $key, string $requestHash): SagaRun|SagaAnswer
    {
        if ($key !== null) {
            $claim = $work->keys->claim($key, $requestHash);

            if (! $claim->claimed) {
                return $claim->storedHash !== $requestHash
                    ? new SagaAnswer(keyReused: true)
                    : SagaAnswer::of($work->runs->find((string) $claim->storedReservationCode), $claim->storedReservationCode);
            }
        }

        $held = $work->service->hold($guest, $room, $stay);

        if ($held->outcome !== BookingOutcome::Held) {
            if ($key !== null) {
                $work->keys->release($key); // refused before anything was written: a later attempt may try again
            }

            return new SagaAnswer(refused: $held->outcome);
        }

        // The reservation (Pending), its run and its key: one transaction, because they share a database.
        $run = new SagaRun((string) $held->reservationCode, SagaRun::ROOM_RESERVED, (string) $guest->email,
            BookingService::DEPOSIT_PER_NIGHT_CENTS * $stay->nights(), 'c-' . $held->reservationCode);
        $work->runs->start($run);

        if ($key !== null) {
            $work->keys->complete($key, $run->reservationId);
        }

        return $run;
    }

    // ------------------------------------------------------------------ steps 2 to 4

    private function drive(SagaRun $run): void
    {
        // Each step hands on the run as it now stands, so the next step writes what this one decided.
        try {
            if ($run->state === SagaRun::ROOM_RESERVED) {
                $run = $this->charge($run);
            }

            if ($run->state === SagaRun::CHARGED) {
                $run = $this->confirm($run);
            }

            if ($run->state === SagaRun::COMPENSATING) {
                $this->refund($run);
            }
        } catch (LostRace) {
            // another driver has this run; its decision is in saga_runs for the answer
        }
    }

    private function charge(SagaRun $run): SagaRun
    {
        // The request id was made once, in step 1, and is sent unchanged on every attempt: the card company
        // answers a charge it has already made from its own record, and takes nothing twice.
        $charged = $this->card->charge($run->chargeRequest, $run->reservationId, $run->guestEmail, $run->amountCents);

        if ($charged === ChargeStatus::Charged) {
            ($this->afterCharge)($run->chargeRequest);
            $moved = $run->with(['state' => SagaRun::CHARGED]);
            ($this->hotel)(fn (HotelWork $work) => self::move($work, $moved, SagaRun::ROOM_RESERVED));

            return $moved;
        }

        if ($charged === ChargeStatus::Declined) {
            // Nothing was taken, so nothing is owed: straight to compensated.
            return $this->notBooked($run->with(['state' => SagaRun::COMPENSATED, 'outcome' => SagaOutcome::DepositDeclined]), SagaRun::ROOM_RESERVED);
        }

        // Unavailable: nobody knows whether the money moved. The amends assume it did - a refund of a charge
        // the card company never made voids it instead.
        return $this->notBooked($run->with(['state' => SagaRun::COMPENSATING, 'outcome' => SagaOutcome::DepositUnconfirmed,
            'refundRequest' => 'r-' . $run->reservationId]), SagaRun::ROOM_RESERVED);
    }

    private function confirm(SagaRun $run): SagaRun
    {
        $decided = ($this->hotel)(function (HotelWork $work) use ($run): SagaRun {
            if ($work->service->canConfirm($run->reservationId)) {
                $booked = $run->with(['state' => SagaRun::DONE, 'outcome' => SagaOutcome::Booked]);
                self::move($work, $booked, SagaRun::CHARGED);      // the first write of the step
                $work->service->confirm($run->reservationId);      // Confirmed, and the outbox row

                return $booked;
            }

            // The front desk says no: the room went out of service while the deposit was being taken.
            $refused = $run->with(['state' => SagaRun::COMPENSATING, 'outcome' => SagaOutcome::RoomWithdrawn,
                'refundRequest' => 'r-' . $run->reservationId]);
            self::decideNotBooked($work, $refused, SagaRun::CHARGED);

            return $refused;
        });
        ($this->roomsChanged)();

        return $decided;
    }

    private function refund(SagaRun $run): void
    {
        $refundRequest = $run->refundRequest ?? 'r-' . $run->reservationId;
        $refunded = $this->card->refund($refundRequest, $run->chargeRequest, $run->reservationId, $run->guestEmail, $run->amountCents);

        if ($refunded === RefundStatus::Refunded) {
            ($this->hotel)(fn (HotelWork $work) => self::move($work, $run->with(['state' => SagaRun::COMPENSATED]), SagaRun::COMPENSATING));
        } elseif ($refunded === RefundStatus::Refused) {
            // Retrying will not help: the card is closed. Written down, so a person finds it.
            $note = "refund {$refundRequest} refused: the card is closed";
            ($this->hotel)(fn (HotelWork $work) => self::move($work, $run->with(['state' => SagaRun::STUCK, 'note' => $note]), SagaRun::COMPENSATING));
        }
        // Unavailable: the run stays compensating, and the next start tries the refund again.
    }

    private function notBooked(SagaRun $decided, string $fromState): SagaRun
    {
        ($this->hotel)(fn (HotelWork $work) => self::decideNotBooked($work, $decided, $fromState));
        ($this->roomsChanged)();

        return $decided;
    }

    /** The compare-and-set, always a step's first write: if another driver got there first, the step rolls back and this driver stops. */
    private static function move(HotelWork $work, SagaRun $run, string $fromState): void
    {
        if (! $work->runs->move($run, $fromState)) {
            throw new LostRace("{$run->reservationId} is no longer {$fromState}");
        }
    }

    /**
     * The decision "not booked", in one transaction: the run's new state, the room let go, the key freed.
     * The room does not wait for the refund - that is the card company's business, and may take a while.
     */
    private static function decideNotBooked(HotelWork $work, SagaRun $decided, string $fromState): void
    {
        self::move($work, $decided, $fromState);
        $work->service->release($decided->reservationId);
        $work->keys->releaseFor($decided->reservationId);
    }
}
