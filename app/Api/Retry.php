<?php

declare(strict_types=1);

namespace App\Api;

use Closure;
use Throwable;

/**
 * P11 Step 6 · Retrying without making the problem worse.
 *
 * Two rules, and a third that matters more than both.
 *   backoff   wait longer after each failure - 100 ms, 200, 400 ... up to a 3200 ms ceiling
 *   jitter    wait a RANDOM time between 0 and that ceiling, so clients that failed together do not
 *             come back together and re-create the overload that caused the failure
 *   deadline  stop when the next wait would end past the moment the caller stops waiting
 *
 * The deadline is measured on a clock started before the first attempt, so it counts the attempts as
 * well as the waits: an attempt that takes 5 s to fail uses 5 s of a 10 s deadline.
 * Retry only what may succeed next time (a timeout, a connection failure, a 503) - never a 400 or 422.
 */
final class Retry
{
    public const BASE_MS = 100;

    public const CEILING_MS = 3200;

    /**
     * Runs $operation until it returns without throwing, or until the deadline; the last failure is
     * rethrown, so a caller that ran out of budget is told why.
     * $wait picks the pause for a ceiling, $sleep takes it, $now reads the clock in milliseconds;
     * a test passes its own to count them.
     *
     * @template T
     * @param  Closure(): T  $operation
     * @return T
     */
    public static function withBackoff(
        Closure $operation,
        int $deadlineMs,
        ?Closure $wait = null,
        ?Closure $sleep = null,
        ?Closure $now = null,
    ): mixed {
        $wait ??= static fn (int $ceiling): int => random_int(0, $ceiling);        // full jitter
        $sleep ??= static function (int $milliseconds): void {
            usleep($milliseconds * 1000);
        };
        $now ??= static fn (): int => intdiv(hrtime(true), 1_000_000);              // monotonic

        $start = $now();
        $ceiling = self::BASE_MS;

        while (true) {
            try {
                return $operation();
            } catch (Throwable $failure) {
                $pause = $wait($ceiling);

                // Ask BEFORE waiting: a wait that ends past the deadline is time spent on an answer
                // nobody will read. The clock has also run during the attempt itself.
                if ($now() - $start + $pause > $deadlineMs) {
                    throw $failure;
                }

                $sleep($pause);
                $ceiling = min($ceiling * 2, self::CEILING_MS);
            }
        }
    }
}
