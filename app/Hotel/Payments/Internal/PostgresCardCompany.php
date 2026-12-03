<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\CardCompany;
use App\Hotel\Payments\ChargeStatus;
use App\Hotel\Payments\RefundStatus;
use Illuminate\Database\Connection;
use Illuminate\Database\DatabaseManager;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12c: the card company's database (connection `payments`: hotel_payments, tables from db/payments.sql).
 * In real life this is somebody else's code. Read it for one idea: every call carries a request id, and
 * the card company writes down what it decided for that id in the same transaction as the money. Asked
 * again, it answers from that record.
 *
 * Every call is one transaction of its own, committed before it answers - nothing waits for the hotel.
 */
final class PostgresCardCompany implements CardCompany
{
    public function __construct(
        private readonly DatabaseManager $db,
        private readonly string $connection = 'payments',
    ) {
    }

    public function charge(string $requestId, string $reservationId, string $guestEmail, int $amountCents): ChargeStatus
    {
        $amount = self::euros($amountCents);

        try {
            return $this->card()->transaction(function (Connection $card) use ($requestId, $reservationId, $guestEmail, $amount): ChargeStatus {
                // 1. Claim the request id. Seen before: the answer is whatever was decided then.
                $claimed = $card->select(
                    "INSERT INTO charges (request_id, reservation_id, guest_email, kind, amount) VALUES (?, ?, ?, 'charge', ?)
                     ON CONFLICT (request_id) DO NOTHING RETURNING request_id",
                    [$requestId, $reservationId, $guestEmail, $amount],
                );

                if ($claimed === []) {
                    $kind = $card->scalar('SELECT kind FROM charges WHERE request_id = ?', [$requestId]);

                    return $kind === 'charge' ? ChargeStatus::Charged : ChargeStatus::Declined;
                }

                // 2. Take the money - only from an open card with enough on it.
                $taken = $card->affectingStatement(
                    'UPDATE accounts SET balance = balance - ? WHERE guest_email = ? AND NOT closed AND balance >= ?',
                    [$amount, $guestEmail, $amount],
                );

                if ($taken === 0) {
                    // A decline is a decision too, kept under the same id: asked again, it stays Declined.
                    $card->update("UPDATE charges SET kind = 'declined', amount = 0 WHERE request_id = ?", [$requestId]);

                    return ChargeStatus::Declined;
                }

                return ChargeStatus::Charged;
            });
        } catch (QueryException|PDOException $error) {
            return $this->unreachable($error) ? ChargeStatus::Unavailable : throw $error;
        }
    }

    public function refund(string $requestId, string $chargeRequest, string $reservationId, string $guestEmail, int $amountCents): RefundStatus
    {
        $amount = self::euros($amountCents);

        try {
            return $this->card()->transaction(function (Connection $card) use ($requestId, $chargeRequest, $reservationId, $guestEmail, $amount): RefundStatus {
                // 1. Void the charge id first. A row back means it was never charged - and now never will be:
                //    a charge still on its way meets this row and answers Declined.
                $voided = $card->select(
                    "INSERT INTO charges (request_id, reservation_id, guest_email, kind, amount) VALUES (?, ?, ?, 'void', 0)
                     ON CONFLICT (request_id) DO NOTHING RETURNING request_id",
                    [$chargeRequest, $reservationId, $guestEmail],
                );

                if ($voided !== []) {
                    return RefundStatus::Refunded;
                }

                if ($card->scalar('SELECT kind FROM charges WHERE request_id = ?', [$chargeRequest]) !== 'charge') {
                    return RefundStatus::Refunded; // declined or already voided: nothing was taken
                }

                // 2. Claim the refund's own id: seen before means it was already given back.
                $claimed = $card->select(
                    "INSERT INTO charges (request_id, reservation_id, guest_email, kind, amount) VALUES (?, ?, ?, 'refund', ?)
                     ON CONFLICT (request_id) DO NOTHING RETURNING request_id",
                    [$requestId, $reservationId, $guestEmail, $amount],
                );

                if ($claimed === []) {
                    return RefundStatus::Refunded;
                }

                // 3. Give the money back - a closed card cannot take it.
                $given = $card->affectingStatement(
                    'UPDATE accounts SET balance = balance + ? WHERE guest_email = ? AND NOT closed',
                    [$amount, $guestEmail],
                );

                if ($given === 0) {
                    throw new RefundRefused($requestId); // rolls the refund row back: the hotel still owes the money
                }

                return RefundStatus::Refunded;
            });
        } catch (RefundRefused) {
            return RefundStatus::Refused;
        } catch (QueryException|PDOException $error) {
            return $this->unreachable($error) ? RefundStatus::Unavailable : throw $error;
        }
    }

    private function card(): Connection
    {
        return $this->db->connection($this->connection);
    }

    private static function euros(int $cents): string
    {
        return number_format($cents / 100, 2, '.', '');
    }

    /**
     * SQLSTATE class 08 (connection) or 57 (shutting down), or a connection that never answered. A failed
     * connect is a bare PDOException whose code is the driver's: the SQLSTATE is read from the message.
     * Anything else - a deadlock, say - is a real fault, and the request answers 500.
     */
    private function unreachable(QueryException|PDOException $error): bool
    {
        $state = (string) ($error->errorInfo[0] ?? (preg_match('/SQLSTATE\[(\w{5})\]/', $error->getMessage(), $found) === 1 ? $found[1] : $error->getCode()));
        $unreachable = str_starts_with($state, '08') || str_starts_with($state, '57')
            || str_contains($error->getMessage(), 'Connection refused')
            || str_contains($error->getMessage(), 'server closed the connection');

        if ($unreachable) {
            $this->db->purge($this->connection); // the next call connects afresh
        }

        return $unreachable;
    }
}
