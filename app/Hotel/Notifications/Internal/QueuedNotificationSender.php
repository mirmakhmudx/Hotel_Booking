<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\NotificationCounts;

/**
 * P10 · Takes confirmations off the request and leaves them for a background worker.
 *
 * It keeps the NotificationSender promise, so BookingService cannot tell the difference: the booking
 * hands over a Confirmation and carries on. What changes is WHEN the email is sent (later, by
 * NotificationWorker in its own process: php artisan hotel:notifications) and what happens when
 * there are more of them than the worker can keep up with: the queue is bounded, and a confirmation
 * that does not fit is refused and counted, never waited for. A refused confirmation is not a failed
 * booking: the room is already the guest's. It is not free either, and the rejected counter is what
 * makes that cost visible.
 */
final class QueuedNotificationSender implements CountingNotificationSender
{
    public function __construct(private readonly BoundedQueue $queue)
    {
    }

    /** Never waits. If the queue itself cannot be reached it throws, and R6 keeps the booking. */
    public function sendConfirmation(Confirmation $confirmation): void
    {
        $this->queue->offer($confirmation); // accepted or rejected: the queue counts it either way
    }

    public function counts(): NotificationCounts
    {
        return $this->queue->counts();
    }
}
