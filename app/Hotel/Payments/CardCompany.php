<?php

declare(strict_types=1);

namespace App\Hotel\Payments;

/**
 * Payments' public contract. P12c: the money is with a card company now - another company's system. It
 * commits every charge and refund at once and offers exactly two calls, each carrying a request id the
 * hotel made. It will never hold a transaction open for the hotel, so two-phase commit (P12b) is off the
 * table and the booking is a saga.
 *
 * A request id the card company has seen is answered from its own record and never acted on twice, so
 * the hotel may send the same call as often as it likes. Amounts are in cents.
 */
interface CardCompany
{
    /** Takes the amount from the guest's card. Declined: nothing was taken, and this request id will always answer Declined. */
    public function charge(string $requestId, string $reservationId, string $guestEmail, int $amountCents): ChargeStatus;

    /**
     * Gives back what $chargeRequest took. A charge the card company never received is voided instead, so
     * it can never be taken later; that answers Refunded too - nothing is owed.
     */
    public function refund(string $requestId, string $chargeRequest, string $reservationId, string $guestEmail, int $amountCents): RefundStatus;
}
