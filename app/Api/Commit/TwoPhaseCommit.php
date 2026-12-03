<?php

declare(strict_types=1);

namespace App\Api\Commit;

use Closure;

/**
 * P12b: the coordinator. Commits the work every participant holds for one job, or none of it:
 *
 *   phase one   PREPARE TRANSACTION on each participant - everybody promises, or nobody commits
 *   decision    one row in the decisions table, committed before anybody is told
 *   phase two   COMMIT PREPARED on each - never undone once the decision is written
 */
final class TwoPhaseCommit
{
    /** @var Closure(string): void */
    private readonly Closure $betweenPhases;

    /** @var Closure(string): void */
    private readonly Closure $say;

    /**
     * @param  (Closure(string): void)|null  $betweenPhases  called after the decision is written and before
     *                                                      anybody is told; HOTEL_CRASH_BETWEEN_PHASES stops the process there
     * @param  (Closure(string): void)|null  $say  where "Not finished" lines go (the log, in the app)
     */
    public function __construct(
        private readonly DecisionLog $log,
        ?Closure $betweenPhases = null,
        ?Closure $say = null,
    ) {
        $this->betweenPhases = $betweenPhases ?? static function (string $job): void {
        };
        $this->say = $say ?? static function (string $line): void {
            error_log($line);
        };
    }

    /** @param  list<Participant>  $participants */
    public function commit(string $job, array $participants): Outcome
    {
        // Phase one: everybody promises, or nobody commits.
        $asked = [];

        foreach ($participants as $participant) {
            $asked[] = $participant;

            if (! $participant->prepare(self::gid($participant, $job))) {
                $this->abort($job, $asked);

                return Outcome::Aborted;
            }
        }

        // The decision, on the coordinator's own connection, before anybody is told. If it cannot be
        // written, it is unknown whether it was: everything stays prepared, and a person decides.
        if (! $this->log->write($job, 'commit')) {
            $names = implode(' and ', array_map(fn (Participant $participant): string => self::gid($participant, $job), $participants));
            ($this->say)("Not finished: {$names} are prepared and the decision for {$job} may not be written; "
                . 'read the decisions table and finish both by hand (docs/two-databases.md).');

            throw new DecisionNotWritten($job);
        }

        ($this->betweenPhases)($job);

        // Phase two: a participant that promised may not refuse, and the decision may not be taken back.
        // One that does not answer is finished later, by hand - never undone.
        foreach ($participants as $participant) {
            $gid = self::gid($participant, $job);

            if (! $participant->commitPrepared($gid)) {
                ($this->say)("Not finished: COMMIT PREPARED '{$gid}' did not go through. The decision is commit, "
                    . 'so finish it by hand (docs/two-databases.md).');
            }
        }

        return Outcome::Committed;
    }

    /** @param  list<Participant>  $asked */
    private function abort(string $job, array $asked): void
    {
        // Nobody was told to commit, so undoing is safe. The row is for people reading the log: with no
        // row at all the answer would be the same, because "commit" is always written first.
        $this->log->write($job, 'abort');

        // Every participant that was asked, the one that said no included: if its answer was lost on the
        // way back, its promise may have landed. A participant that PostgreSQL answered "no" leaves it alone.
        foreach ($asked as $participant) {
            $participant->rollbackPrepared(self::gid($participant, $job));
        }
    }

    private static function gid(Participant $participant, string $job): string
    {
        return $participant->name() . '-' . $job;
    }
}
