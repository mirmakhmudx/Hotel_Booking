<?php

declare(strict_types=1);

namespace App\Api\Saga;

/**
 * What the guest is told - written down with the decision, so a repeat is told the same.
 * A charge and its refund are not P12b's Unavailable or NotBooked, which promised "nothing was taken":
 * they get titles of their own, and the old titles keep their meaning.
 */
enum SagaOutcome: string
{
    case Booked = 'Booked';
    case DepositDeclined = 'DepositDeclined';
    case RoomWithdrawn = 'RoomWithdrawn';
    case DepositUnconfirmed = 'DepositUnconfirmed';
}
