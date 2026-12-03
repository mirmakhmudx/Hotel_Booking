<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

enum PaymentStatus: string
{
    case Paid = 'Paid';
    case Declined = 'Declined';
    // P12b: the payments database did not answer, so nothing is known about the money.
    case Unavailable = 'Unavailable';
}
