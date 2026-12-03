<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

enum BookingOutcome: string
{
    case Accepted = 'Accepted';
    case Unavailable = 'Unavailable';
    case InvalidDates = 'InvalidDates';
    // P12c: the saga's first step went through - the room is held (Pending), nothing is paid yet.
    case Held = 'Held';
}
