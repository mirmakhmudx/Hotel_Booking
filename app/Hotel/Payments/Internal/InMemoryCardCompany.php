<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\CardCompany;
use App\Hotel\Payments\ChargeStatus;
use App\Hotel\Payments\RefundStatus;

/**
 * P12c: the card company in arrays, for the saga tests and HOTEL_PAYMENTS=memory. Same answers as
 * PostgresCardCompany: one decision per request id, a refund of nothing voids the charge id.
 */
final class InMemoryCardCompany implements CardCompany
{
    /** The four guests' cards in cents, as db/payments.sql opens them. */
    public const STARTING_BALANCES = [
        'maya@example.com' => 50000,
        'omar@example.com' => 50000,
        'nora@example.com' => 50000,
        'ali@example.com' => 10000,
    ];

    /** @var array<string, array{0: string, 1: int}> request id -> [kind, amount in cents] */
    public array $charges = [];

    /** @var list<string> every call, in order: what a test reads */
    public array $calls = [];

    /**
     * @param  array<string, int>  $balances
     * @param  list<string>  $closed  the guests whose card is closed
     */
    public function __construct(public array $balances = self::STARTING_BALANCES, public array $closed = [])
    {
    }

    public function charge(string $requestId, string $reservationId, string $guestEmail, int $amountCents): ChargeStatus
    {
        $this->calls[] = "charge {$requestId}";

        if (isset($this->charges[$requestId])) {
            return $this->charges[$requestId][0] === 'charge' ? ChargeStatus::Charged : ChargeStatus::Declined;
        }

        $balance = $this->balances[$guestEmail] ?? null;

        if ($balance === null || $balance < $amountCents || in_array($guestEmail, $this->closed, true)) {
            $this->charges[$requestId] = ['declined', 0];

            return ChargeStatus::Declined;
        }

        $this->balances[$guestEmail] = $balance - $amountCents;
        $this->charges[$requestId] = ['charge', $amountCents];

        return ChargeStatus::Charged;
    }

    public function refund(string $requestId, string $chargeRequest, string $reservationId, string $guestEmail, int $amountCents): RefundStatus
    {
        $this->calls[] = "refund {$requestId}";

        if (! isset($this->charges[$chargeRequest])) {
            $this->charges[$chargeRequest] = ['void', 0];

            return RefundStatus::Refunded;
        }

        if ($this->charges[$chargeRequest][0] !== 'charge' || isset($this->charges[$requestId])) {
            return RefundStatus::Refunded;
        }

        if (in_array($guestEmail, $this->closed, true)) {
            return RefundStatus::Refused;
        }

        $this->balances[$guestEmail] += $amountCents;
        $this->charges[$requestId] = ['refund', $amountCents];

        return RefundStatus::Refunded;
    }
}
