<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;

/**
 * P12b: the payments database in an array, for the deposit tests and HOTEL_PAYMENTS=memory.
 *
 * It has no transactions, like InMemoryReservationStore: a deposit taken here stays taken. In
 * PostgreSQL the unit of work rolls the two databases back together.
 */
final class InMemoryPaymentService implements PaymentService
{
    /** The four guests' accounts in cents, as db/payments.sql opens them in the payments database. */
    public const STARTING_BALANCES = [
        'maya@example.com' => 50000,
        'omar@example.com' => 50000,
        'nora@example.com' => 50000,
        'ali@example.com' => 10000,
    ];

    /** @var array<string, int> reservation id -> the deposit taken for it, in cents */
    public array $taken = [];

    /** @param  array<string, int>  $balances  guest e-mail -> balance in cents */
    public function __construct(public array $balances = self::STARTING_BALANCES)
    {
    }

    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus
    {
        $balance = $this->balances[$guestEmail] ?? null;

        if ($balance === null || $balance < $amountCents) {
            return PaymentStatus::Declined;
        }

        $this->balances[$guestEmail] = $balance - $amountCents;
        $this->taken[$reservationId] = $amountCents;

        return PaymentStatus::Paid;
    }
}
