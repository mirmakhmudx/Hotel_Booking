<?php

declare(strict_types=1);

namespace App\Api\Saga;

use Illuminate\Support\Facades\DB;

/** P12c: saga_runs in the hotel database, on the default connection - the step's own transaction. */
final class PostgresSagaLog implements SagaLog
{
    private const COLUMNS = 'reservation_id, state, guest_email, amount, charge_request, refund_request, outcome, note';

    public function start(SagaRun $run): void
    {
        DB::insert('INSERT INTO saga_runs (reservation_id, state, guest_email, amount, charge_request) VALUES (?, ?, ?, ?, ?)',
            [$run->reservationId, $run->state, $run->guestEmail, self::euros($run->amountCents), $run->chargeRequest]);
    }

    public function move(SagaRun $run, string $fromState): bool
    {
        return DB::update(
            'UPDATE saga_runs SET state = ?, refund_request = ?, outcome = ?, note = ?, updated_at = now()
             WHERE reservation_id = ? AND state = ?',
            [$run->state, $run->refundRequest, $run->outcome?->value, $run->note, $run->reservationId, $fromState],
        ) === 1;
    }

    public function find(string $reservationId): ?SagaRun
    {
        $row = DB::selectOne('SELECT ' . self::COLUMNS . ' FROM saga_runs WHERE reservation_id = ?', [$reservationId]);

        return $row === null ? null : self::toRun($row);
    }

    public function unfinished(): array
    {
        $rows = DB::select('SELECT ' . self::COLUMNS . " FROM saga_runs WHERE state IN ('room_reserved', 'charged', 'compensating') ORDER BY reservation_id");

        return array_map(self::toRun(...), $rows);
    }

    private static function toRun(object $row): SagaRun
    {
        return new SagaRun($row->reservation_id, $row->state, $row->guest_email, (int) round(((float) $row->amount) * 100),
            $row->charge_request, $row->refund_request, $row->outcome === null ? null : SagaOutcome::from($row->outcome), $row->note);
    }

    private static function euros(int $cents): string
    {
        return number_format($cents / 100, 2, '.', '');
    }
}
