<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

enum ChargeStatus: string
{
    case Charged = 'Charged';
    case Declined = 'Declined';
    // The card company did not answer: nothing is known about the money.
    case Unavailable = 'Unavailable';
}
