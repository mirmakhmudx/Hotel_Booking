<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Console\RaceRunner;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use Illuminate\Console\Command;

/**
 * P09: the real race, two PHP processes per pair, against the database.
 * The database constraint always stays ON: this command never drops it (ADR-003).
 * The runs "without the constraint" were a P09 experiment; their results are in
 * docs/interleaving.md and docs/p09-protect-the-last-seat.md.
 */
final class HotelRace extends Command
{
    protected $signature = 'hotel:race
        {--strategy=lock : unprotected | atomic | optimistic | lock | all}
        {--pairs=100 : how many pairs of guests (S2 asks for 100)}
        {--pause=200 : milliseconds between the check and the save}
        {--force : do not ask before deleting all reservations}';

    protected $description = 'P09: pairs of guests (two real processes each) book the same room at the same moment (DELETES all reservations)';

    public function handle(RaceRunner $runner): int
    {
        // Two races at once share one table and one constraint and spoil each other: allow only one.
        $lock = fopen(storage_path('framework/hotel-race.lock'), 'c'); // released when this process ends

        if ($lock === false || ! flock($lock, LOCK_EX | LOCK_NB)) {
            $this->error('Another hotel:race is already running. Wait for it to finish before starting a new one.');

            return self::FAILURE;
        }

        if (! $this->option('force')
            && ! $this->confirm('hotel:race deletes ALL reservations in database "' . config('database.connections.' . config('database.default') . '.database') . '". Continue?')) {
            $this->line('Nothing was changed.');

            return self::FAILURE;
        }

        if (! NoDoubleBookingConstraint::exists()) {
            $this->error('The database constraint ' . NoDoubleBookingConstraint::NAME . ' is missing. Run: php artisan migrate');

            return self::FAILURE;
        }

        $names = $this->option('strategy') === 'all'
            ? array_map(static fn (ConcurrencyStrategy $s): string => $s->value, ConcurrencyStrategy::cases())
            : [(string) $this->option('strategy')];

        $failed = false;
        $this->line('Database constraint: ON');

        foreach ($names as $name) {
            $failed = $this->runOne(ConcurrencyStrategy::from($name), $runner) || $failed;
        }

        return $failed ? self::FAILURE : self::SUCCESS;
    }

    private function runOne(ConcurrencyStrategy $strategy, RaceRunner $runner): bool
    {
        $pairs = max(1, (int) $this->option('pairs'));
        $results = $runner->run($strategy, $pairs, max(0, (int) $this->option('pause')));

        $double = count(array_filter($results, static fn (array $r): bool => $r['confirmed'] > 1));
        $oneWinner = count(array_filter($results, static fn (array $r): bool => $r['confirmed'] === 1 && $r['accepted'] === 1));
        $refused = count(array_filter($results, static fn (array $r): bool => array_intersect(['RefusedByDatabase', 'DeadlockVictim'], $r['answers']) !== []));
        $other = $pairs - $double - $oneWinner;

        $this->line(sprintf(
            '%-12s pairs=%d  exactly-one-booked=%d  DOUBLE BOOKINGS=%d  other=%d  (second guest stopped by the database: %d)',
            $strategy->value, $pairs, $oneWinner, $double, $other, $refused,
        ));

        foreach ($results as $r) {
            if ($r['confirmed'] !== 1 || $r['accepted'] !== 1) {
                $this->line(sprintf('  pair %d: confirmed=%d answers=[%s]', $r['pair'], $r['confirmed'], implode(' | ', $r['answers'])));
            }
        }

        return $double > 0;
    }
}
