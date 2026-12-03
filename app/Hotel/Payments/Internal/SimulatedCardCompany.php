<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\CardCompany;
use App\Hotel\Payments\ChargeStatus;
use App\Hotel\Payments\RefundStatus;

/**
 * Simulated: no card and no database. Every charge and every refund goes through.
 * HOTEL_PAYMENTS=simulated - the tests written before P12c, which book with any e-mail address.
 */
final class SimulatedCardCompany implements CardCompany
{
    public function charge(string $requestId, string $reservationId, string $guestEmail, int $amountCents): ChargeStatus
    {
        return ChargeStatus::Charged;
    }

    public function refund(string $requestId, string $chargeRequest, string $reservationId, string $guestEmail, int $amountCents): RefundStatus
    {
        return RefundStatus::Refunded;
    }
}
