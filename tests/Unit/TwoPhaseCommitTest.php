<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Api\Commit\DecisionLog;
use App\Api\Commit\Outcome;
use App\Api\Commit\Participant;
use App\Api\Commit\TwoPhaseCommit;
use PHPUnit\Framework\TestCase;

/**
 * P12b: the coordinator with databases that only write down what they were asked, in the SQL a real one
 * would run. The event lists are the lecture's protocol, in order.
 */
final class TwoPhaseCommitTest extends TestCase
{
    /** @var list<string> */
    private array $events = [];

    public function test_the_decision_is_written_before_anybody_is_told_to_commit(): void
    {
        $outcome = $this->coordinator()->commit('R101', [$this->database('booking'), $this->database('payment')]);

        $this->assertSame(Outcome::Committed, $outcome);
        $this->assertSame([
            "PREPARE TRANSACTION 'booking-R101'",
            "PREPARE TRANSACTION 'payment-R101'",
            'decisions: R101 commit',
            "COMMIT PREPARED 'booking-R101'",
            "COMMIT PREPARED 'payment-R101'",
        ], $this->events);
    }

    public function test_a_no_from_payments_undoes_the_promise_of_bookings(): void
    {
        $outcome = $this->coordinator()->commit('R101', [$this->database('booking'), $this->database('payment', votesYes: false)]);

        $this->assertSame(Outcome::Aborted, $outcome);
        // The payments database is told to undo too: its promise may have landed even if its answer did
        // not. Nobody is ever told to commit.
        $this->assertSame([
            "PREPARE TRANSACTION 'booking-R101'",
            "PREPARE TRANSACTION 'payment-R101'",
            'decisions: R101 abort',
            "ROLLBACK PREPARED 'booking-R101'",
            "ROLLBACK PREPARED 'payment-R101'",
        ], $this->events);
    }

    public function test_a_commit_that_fails_after_the_decision_is_never_undone(): void
    {
        $said = [];
        $coordinator = new TwoPhaseCommit($this->log(), null, function (string $line) use (&$said): void {
            $said[] = $line;
        });

        $outcome = $coordinator->commit('R101', [$this->database('booking', commits: false), $this->database('payment')]);

        $this->assertSame(Outcome::Committed, $outcome, 'the decision is commit: the guest is told 201');
        $this->assertNotContains("ROLLBACK PREPARED 'booking-R101'", $this->events);
        $this->assertContains("COMMIT PREPARED 'payment-R101'", $this->events, 'the other one is still finished');
        $this->assertStringContainsString("Not finished: COMMIT PREPARED 'booking-R101'", $said[0]);
    }

    private function coordinator(): TwoPhaseCommit
    {
        return new TwoPhaseCommit($this->log(), null, static function (string $line): void {
        });
    }

    private function log(): DecisionLog
    {
        return new class($this->events) implements DecisionLog
        {
            /** @param  list<string>  $events */
            public function __construct(private array &$events)
            {
            }

            public function write(string $job, string $decision): bool
            {
                $this->events[] = "decisions: {$job} {$decision}";

                return true;
            }
        };
    }

    /** A participant that records each message, and votes and commits as told. */
    private function database(string $name, bool $votesYes = true, bool $commits = true): Participant
    {
        return new class($name, $this->events, $votesYes, $commits) implements Participant
        {
            /** @param  list<string>  $events */
            public function __construct(private readonly string $name, private array &$events, private readonly bool $votesYes, private readonly bool $commits)
            {
            }

            public function name(): string
            {
                return $this->name;
            }

            public function prepare(string $gid): bool
            {
                $this->events[] = "PREPARE TRANSACTION '{$gid}'";

                return $this->votesYes;
            }

            public function commitPrepared(string $gid): bool
            {
                $this->events[] = "COMMIT PREPARED '{$gid}'";

                return $this->commits;
            }

            public function rollbackPrepared(string $gid): void
            {
                $this->events[] = "ROLLBACK PREPARED '{$gid}'";
            }
        };
    }
}
