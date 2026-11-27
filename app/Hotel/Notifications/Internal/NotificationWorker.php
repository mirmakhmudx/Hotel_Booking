<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;
use Closure;
use Throwable;

/**
 * P10 · The background worker: take a job, send it, count it, repeat, with a way to be told to stop.
 *
 * Nobody waits for it: the request that produced the job has already answered, so the worker's speed
 * decides how late the email is, not whether the booking succeeded. The timeout on take() is what lets
 * the loop notice it was asked to stop while the queue is empty.
 */
final class NotificationWorker
{
    public function __construct(
        private readonly BoundedQueue $queue,
        private readonly NotificationSender $delivery,
    ) {
    }

    /**
     * Runs until $shouldStop() says so. Then, with $drain, it keeps sending until the queue is empty or
     * $drainSeconds have passed; without it, it stops after the job in hand and leaves the rest queued.
     *
     * @param  Closure(): bool  $shouldStop
     * @param  (Closure(string): void)|null  $say
     */
    public function run(Closure $shouldStop, bool $drain = true, float $drainSeconds = 30, ?Closure $say = null): void
    {
        $say ??= static function (string $line): void {
        };

        while (! $shouldStop()) {
            $confirmation = $this->queue->take(1.0);

            if ($confirmation !== null) {
                $this->send($confirmation);
            }
        }

        $counts = $this->queue->counts();
        $say("Stopping with {$counts->accepted} confirmations accepted and {$counts->completed} sent so far...");

        if (! $drain) {
            $say('(no drain)');

            return;
        }

        $say("Draining the notification queue: {$counts->queued} to go");
        $deadline = microtime(true) + $drainSeconds;

        while (microtime(true) < $deadline && ($confirmation = $this->queue->take(0)) !== null) {
            $this->send($confirmation);
        }

        if ($this->queue->counts()->queued > 0) {
            $say("Drain time limit ({$drainSeconds} s) reached: {$this->queue->counts()->queued} left in the queue.");
        }
    }

    /** Sends everything that is queued now, then returns. For tests and --stop-when-empty. */
    public function drainNow(): void
    {
        while (($confirmation = $this->queue->take(0)) !== null) {
            $this->send($confirmation);
        }
    }

    private function send(Confirmation $confirmation): void
    {
        try {
            $this->delivery->sendConfirmation($confirmation);
            $this->queue->completed();
        } catch (Throwable $failure) {
            // A confirmation that could not be sent is lost, and saying so is the point: it stays
            // counted as accepted but never completed, so accepted != completed + queued.
            report($failure);
        }
    }
}
