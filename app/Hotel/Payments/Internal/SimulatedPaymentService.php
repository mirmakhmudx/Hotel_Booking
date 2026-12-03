<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;

/**
 * Simulated: no account and no database. A positive amount is Paid; anything else is Declined.
 * HOTEL_PAYMENTS=simulated - the tests written before P12b, which book with any e-mail address.
 */
final class SimulatedPaymentService implements PaymentService
{
    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus
    {
        return $amountCents > 0 ? PaymentStatus::Paid : PaymentStatus::Declined;
    }
}
