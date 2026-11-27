<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Notifications\Internal\InMemoryBoundedQueue;
use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Notifications\Internal\QueuedNotificationSender;
use App\Hotel\Notifications\Internal\RedisBoundedQueue;
use Carbon\CarbonImmutable;
use Illuminate\Support\Facades\Redis;
use Tests\TestCase;
use Throwable;

/** P10 Step 5: the three queue tests of the activity sheet, plus the Redis bound the web app uses. */
final class NotificationQueueTest extends TestCase
{
    public function test_a_booking_does_not_wait_for_a_slow_confirmation(): void
    {
        // The whole point of the queue: a one-second email must not cost the guest a second.
        $slow = new EmailNotificationSender(sendSeconds: 1);
        $queue = new InMemoryBoundedQueue(capacity: 10);
        $notifications = new QueuedNotificationSender($queue);

        $started = microtime(true);
        $notifications->sendConfirmation($this->confirmation(1));
        $elapsedMs = (microtime(true) - $started) * 1000;

        $this->assertLessThan(100, $elapsedMs, 'handing the email to the queue must be immediate');
        $this->assertSame(0, $slow->sent());
        $this->assertSame(1, $notifications->counts()->accepted);
    }

    public function test_a_burst_larger_than_the_bound_is_refused_and_counted(): void
    {
        // Thirty confirmations into a queue of ten. What is asserted is what the bound promises,
        // not an exact split: over HTTP the worker may free a slot during the burst.
        $notifications = new QueuedNotificationSender(new InMemoryBoundedQueue(capacity: 10));

        for ($number = 0; $number < 30; $number++) {
            $notifications->sendConfirmation($this->confirmation($number));
        }

        $counts = $notifications->counts();
        $this->assertSame(30, $counts->accepted + $counts->rejected);
        $this->assertLessThanOrEqual(10, $counts->queued, 'the queue never grows past its bound');
        $this->assertGreaterThan(0, $counts->rejected, 'and the bound really did refuse some');
        // At most one job per worker can be in flight: taken off the queue, not completed yet.
        $this->assertGreaterThanOrEqual(0, $counts->inFlight());
        $this->assertLessThanOrEqual(1, $counts->inFlight());
    }

    public function test_a_drained_shutdown_finishes_everything_it_accepted(): void
    {
        $slow = new EmailNotificationSender(sendSeconds: 0.02);
        $queue = new InMemoryBoundedQueue(capacity: 10);
        $notifications = new QueuedNotificationSender($queue);

        for ($number = 0; $number < 10; $number++) {
            $notifications->sendConfirmation($this->confirmation($number));
        }

        // Asked to stop straight away, but with the drain: everything accepted is still sent.
        (new NotificationWorker($queue, $slow))->run(fn (): bool => true, drain: true);

        $counts = $notifications->counts();
        $this->assertSame(10, $counts->accepted);
        $this->assertSame(10, $counts->completed);
        $this->assertSame(0, $counts->queued);
        $this->assertSame(10, $slow->sent());
    }

    public function test_a_stop_without_drain_leaves_the_rest_queued_and_the_books_still_balance(): void
    {
        $queue = new InMemoryBoundedQueue(capacity: 10);
        $notifications = new QueuedNotificationSender($queue);

        for ($number = 0; $number < 10; $number++) {
            $notifications->sendConfirmation($this->confirmation($number));
        }

        (new NotificationWorker($queue, new EmailNotificationSender()))->run(fn (): bool => true, drain: false);

        $counts = $notifications->counts();
        $this->assertSame(0, $counts->completed);
        $this->assertSame(10, $counts->queued);
        $this->assertSame(0, $counts->inFlight(), 'nothing is lost yet: it is lost when the queue itself goes');
    }

    /** The web app's queue: the bound and the counters live in one Lua script in Redis. Skipped without Redis. */
    public function test_the_redis_queue_refuses_past_its_bound_and_counts_both(): void
    {
        try {
            $redis = Redis::connection();
            $redis->command('ping');
        } catch (Throwable $unavailable) {
            $this->markTestSkipped('Redis is not running: ' . $unavailable->getMessage());
        }

        $queue = new RedisBoundedQueue($redis, capacity: 10, name: 'hotel:test:notifications');
        $queue->reset();

        try {
            for ($number = 0; $number < 30; $number++) {
                $queue->offer($this->confirmation($number));
            }

            $counts = $queue->counts();
            $this->assertSame(10, $counts->accepted);
            $this->assertSame(20, $counts->rejected);
            $this->assertSame(10, $counts->queued);

            $first = $queue->take(1.0);
            $this->assertSame('R101', $first?->reservationId, 'first in, first out, and the five fields survive the trip');
            $this->assertSame('2026-12-01', $first?->checkIn->toDateString());

            $sender = new EmailNotificationSender();
            $worker = new NotificationWorker($queue, $sender);
            $worker->drainNow();

            $this->assertSame(9, $sender->sent());
            $this->assertSame(9, $queue->counts()->completed);
            $this->assertSame(1, $queue->counts()->inFlight(), 'the job we took by hand was never completed');
        } finally {
            $queue->reset();
        }
    }

    private function confirmation(int $number): Confirmation
    {
        $night = CarbonImmutable::parse('2026-12-01')->addDays($number % 15);

        return new Confirmation('R' . (101 + $number), "guest{$number}@example.com", $number % 2 === 0 ? 'R7' : 'R8', $night, $night->addDay());
    }
}
