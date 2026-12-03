<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal\Outbox;

use App\Hotel\Notifications\Confirmation;
use Carbon\CarbonImmutable;

/** P12c Step 2: one row of the outbox - "somebody must be told" - as the relay and the email service see it. */
final readonly class Note
{
    public const CONFIRMED = 'BookingConfirmed';

    public function __construct(
        public int $id,
        public string $event,
        public string $reservationId,
        public string $payload, // the JSON text, carried as it is
    ) {
    }

    public static function payloadOf(Confirmation $confirmation): string
    {
        return (string) json_encode([
            'reservationId' => $confirmation->reservationId,
            'guestEmail' => $confirmation->guestEmail,
            'room' => $confirmation->roomNumber,
            'checkIn' => $confirmation->checkIn->toDateString(),
            'checkOut' => $confirmation->checkOut->toDateString(),
        ]);
    }

    public function confirmation(): Confirmation
    {
        $fields = json_decode($this->payload, true);

        return new Confirmation(
            (string) $fields['reservationId'],
            (string) $fields['guestEmail'],
            (string) $fields['room'],
            CarbonImmutable::parse($fields['checkIn']),
            CarbonImmutable::parse($fields['checkOut']),
        );
    }
}
