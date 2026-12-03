<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

enum BookingOutcome: string
{
    case Accepted = 'Accepted';
    case Unavailable = 'Unavailable';
    case InvalidDates = 'InvalidDates';
    // P12b: the guest's account cannot pay the deposit.
    case DepositDeclined = 'DepositDeclined';
    // P12b: the payments database did not answer.
    case PaymentsUnavailable = 'PaymentsUnavailable';
}
