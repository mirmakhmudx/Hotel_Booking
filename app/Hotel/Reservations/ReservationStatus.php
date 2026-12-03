<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/** A fixed list of allowed statuses: nothing else can be stored. */
enum ReservationStatus: string
{
    // P12c: held while the saga is still taking the deposit and asking the front desk. Not booked yet,
    // but the room is held: nobody else can book those nights until it is Confirmed or Cancelled.
    case Pending = 'Pending';
    case Confirmed = 'Confirmed';
    case Cancelled = 'Cancelled';
}
