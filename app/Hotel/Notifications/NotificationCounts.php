<?php

declare(strict_types=1);

namespace App\Hotel\Notifications;

/**
 * P10 · What a queued sender has promised, refused, finished and still owes.
 *
 * Once nothing is in flight, accepted == completed + queued. A worker part-way through sending has
 * taken a job off the queue and not finished it, so with one worker the two sides may differ by one.
 * If they still differ when nothing is in flight, work was lost, and these four numbers are the
 * only place it would show.
 */
final readonly class NotificationCounts
{
    public function __construct(
        public int $accepted,
        public int $rejected,
        public int $completed,
        public int $queued,
    ) {
    }

    /** Taken off the queue but not finished yet (or lost, if no worker is busy). */
    public function inFlight(): int
    {
        return $this->accepted - $this->completed - $this->queued;
    }

    /** @return array{notificationsAccepted: int, notificationsRejected: int, notificationsCompleted: int, notificationsQueued: int} */
    public function asArray(): array
    {
        return [
            'notificationsAccepted' => $this->accepted,
            'notificationsRejected' => $this->rejected,
            'notificationsCompleted' => $this->completed,
            'notificationsQueued' => $this->queued,
        ];
    }

    public function __toString(): string
    {
        return "accepted={$this->accepted} rejected={$this->rejected} completed={$this->completed} queued={$this->queued}";
    }
}
