<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

enum RefundStatus: string
{
    case Refunded = 'Refunded';
    // The card company said no - the card is closed - and asking again will not change that.
    case Refused = 'Refused';
    case Unavailable = 'Unavailable';
}
