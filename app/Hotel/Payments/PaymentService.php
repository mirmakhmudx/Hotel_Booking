<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

/**
 * Payments' public contract. P12b: a booking takes its deposit through it, from the guest's account.
 * The amount is in cents (12000 = 120.00 EUR).
 */
interface PaymentService
{
    /**
     * Takes the deposit for one reservation from the guest's account.
     *
     * Declined when the guest has no account or not enough money in it: nothing is taken then.
     * Unavailable when the payments database did not answer: nothing is known about the money.
     */
    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus;
}
