<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Payments\PaymentStatus;
use Illuminate\Database\DatabaseManager;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12b: takes deposits in the payments database (connection `payments`, tables from db/payments.sql),
 * inside a transaction there that this request opens on its first deposit.
 *
 * Nothing here commits. The unit of work in HotelApiController sees that the payments connection has
 * an open transaction, and commits it together with the booking - two-phase commit - or rolls both back.
 */
final class PostgresPaymentService implements PaymentService
{
    public function __construct(
        private readonly DatabaseManager $db,
        private readonly string $connection = 'payments',
    ) {
    }

    public function takeDeposit(string $reservationId, string $guestEmail, int $amountCents): PaymentStatus
    {
        $payments = $this->db->connection($this->connection);
        $amount = number_format($amountCents / 100, 2, '.', '');

        try {
            if ($payments->transactionLevel() === 0) {
                $payments->beginTransaction();
            }

            // Only an account with enough money matches, so a guest who cannot pay changes nothing.
            // The CHECK (balance >= 0) in db/payments.sql would refuse it too; this way it is an
            // answer rather than an error.
            $taken = $payments->affectingStatement(
                'UPDATE accounts SET balance = balance - ? WHERE guest_email = ? AND balance >= ?',
                [$amount, $guestEmail, $amount],
            );

            if ($taken === 0) {
                return PaymentStatus::Declined;
            }

            $payments->insert(
                'INSERT INTO payments (reservation_id, guest_email, amount) VALUES (?, ?, ?)',
                [$reservationId, $guestEmail, $amount],
            );
        } catch (QueryException|PDOException $error) {
            if (! self::unreachable($error)) {
                throw $error; // a real fault - a deadlock, a missing table - and the request answers 500
            }

            // Stopped, or stopped answering: nothing is known about the money, so the booking must not go ahead.
            report($error);
            $this->db->purge($this->connection); // the next request connects afresh

            return PaymentStatus::Unavailable;
        }

        return PaymentStatus::Paid;
    }

    /** SQLSTATE class 08 (connection) or 57 (server shutting down), or a connection that never answered. */
    private static function unreachable(QueryException|PDOException $error): bool
    {
        // A failed connect is a bare PDOException whose code is the driver's (7), not the SQLSTATE: read
        // the SQLSTATE from errorInfo, or from the message, "SQLSTATE[08006] ...".
        $state = (string) ($error->errorInfo[0] ?? (preg_match('/SQLSTATE\[(\w{5})\]/', $error->getMessage(), $found) === 1 ? $found[1] : $error->getCode()));

        return str_starts_with($state, '08') || str_starts_with($state, '57')
            || str_contains($error->getMessage(), 'Connection refused')
            || str_contains($error->getMessage(), 'could not connect')
            || str_contains($error->getMessage(), 'timeout expired')
            || str_contains($error->getMessage(), 'server closed the connection');
    }
}
