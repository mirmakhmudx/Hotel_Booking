<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationCounts;

/**
 * P10 · The queue between the booking and the worker. It has a capacity, and it keeps its own books:
 * offer() counts every confirmation as accepted or rejected in the same step that decides it.
 */
interface BoundedQueue
{
    /** One attempt that never waits: true if it fitted (accepted), false if the queue was full (rejected). */
    public function offer(Confirmation $confirmation): bool;

    /**
     * The next confirmation, waiting at most $timeoutSeconds for one (0 = do not wait).
     * Null when nothing came. The job is now in flight: call completed() once it is sent.
     */
    public function take(float $timeoutSeconds): ?Confirmation;

    public function completed(): void;

    public function counts(): NotificationCounts;

    public function capacity(): int;

    /** Empties the queue and the counters (tests and tools/queue-trace.sh only). */
    public function reset(): void;
}
