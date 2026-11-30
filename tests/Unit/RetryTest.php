<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Api\Retry;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/** P11 Step 6: backoff, full jitter and a deadline - and the loop really stops. */
final class RetryTest extends TestCase
{
    public function test_the_retry_helper_stops_at_its_deadline(): void
    {
        $attempts = 0;
        $slept = 0;
        $clock = 0;
        $attemptMs = 0; // how long one attempt takes to fail

        $operation = function () use (&$attempts, &$clock, &$attemptMs): string {
            $attempts++;
            $clock += $attemptMs;
            throw new RuntimeException('the server never answered');
        };
        // The waits are fixed at the ceiling and the sleeping is counted rather than done, so the test is
        // fast and exact. The clock is fake too: sleeping moves it on.
        $wait = static fn (int $ceiling): int => $ceiling;
        $sleep = function (int $ms) use (&$slept, &$clock): void {
            $slept += $ms;
            $clock += $ms;
        };
        $now = function () use (&$clock): int {
            return $clock;
        };

        try {
            Retry::withBackoff($operation, 1000, $wait, $sleep, $now);
            $this->fail('An operation that always fails must end in its last failure.');
        } catch (RuntimeException $failure) {
            $this->assertSame('the server never answered', $failure->getMessage());
        }
        $this->assertSame(4, $attempts, 'waits of 100, 200, 400 fit in 1000 ms; the 800 after the fourth does not');
        $this->assertSame(700, $slept, '100 + 200 + 400, and then it stopped');

        // Now each attempt takes 300 ms to fail: the deadline counts the attempts too.
        [$attempts, $slept, $clock, $attemptMs] = [0, 0, 0, 300];
        try {
            Retry::withBackoff($operation, 1000, $wait, $sleep, $now);
            $this->fail('An operation that always fails must end in its last failure.');
        } catch (RuntimeException) {
        }
        $this->assertSame(3, $attempts, 'ends at 300, 700, 1200; at 1200 the 400 ms wait would pass 1000 ms');
        $this->assertSame(300, $slept, '100 + 200, and then it stopped');
    }

    public function test_a_success_after_failures_is_returned_and_the_ceiling_is_capped(): void
    {
        $attempts = 0;
        $ceilings = [];

        $answer = Retry::withBackoff(
            function () use (&$attempts): string {
                if (++$attempts < 8) {
                    throw new RuntimeException('busy');
                }

                return 'R101';
            },
            60_000,
            function (int $ceiling) use (&$ceilings): int {
                $ceilings[] = $ceiling;

                return 0;
            },
            static function (int $ms): void {
            },
        );

        $this->assertSame('R101', $answer);
        $this->assertSame([100, 200, 400, 800, 1600, 3200, 3200], $ceilings);
    }
}
