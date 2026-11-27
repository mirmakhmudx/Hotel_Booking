<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Hotel\Notifications\Internal\BoundedQueue;
use App\Hotel\Notifications\Internal\NotificationWorker;
use Illuminate\Console\Command;

/**
 * P10 · The background worker as its own process. In the activity sheet the worker is a thread inside
 * the app; PHP has no threads, and `php artisan serve` runs every request in a new process, so here the
 * worker is a long-running command next to the app. Both share the queue in Redis.
 *
 *   php artisan hotel:notifications              Ctrl+C drains the queue, then stops
 *   php artisan hotel:notifications --no-drain   Ctrl+C stops at once and leaves the queue as it is
 *   php artisan hotel:notifications --stop-when-empty
 *   php artisan hotel:notifications --reset        empty the queue and the counters (they live in Redis,
 *                                                  so unlike the sheet's in-memory ones they survive a restart)
 *
 * Start it twice for two workers: they share one queue.
 */
final class HotelNotifications extends Command
{
    protected $signature = 'hotel:notifications
        {--no-drain : on Ctrl+C, stop at once and leave the rest in the queue}
        {--drain-seconds=30 : on Ctrl+C, drain for at most this long}
        {--stop-when-empty : send what is queued now, then stop}
        {--reset : empty the queue and set the four counters to zero, then stop}';

    protected $description = 'P10: the worker that sends confirmations from the bounded queue (Ctrl+C drains, then stops)';

    private bool $stopping = false;

    public function handle(NotificationWorker $worker, BoundedQueue $queue): int
    {
        if ($this->option('reset')) {
            $queue->reset();
            $this->line('Queue emptied and counters set to zero. ' . $queue->counts());

            return self::SUCCESS;
        }

        if ($this->option('stop-when-empty')) {
            $worker->drainNow();
            $this->line('Notification worker stopped. ' . $queue->counts());

            return self::SUCCESS;
        }

        if (! function_exists('pcntl_async_signals')) {
            $this->warn('The pcntl extension is missing: Ctrl+C will stop the worker at once, without a drain.');
        } else {
            pcntl_async_signals(true);
            pcntl_signal(SIGINT, fn () => $this->stopping = true);
            pcntl_signal(SIGTERM, fn () => $this->stopping = true);
        }

        $this->line(sprintf(
            'Notification worker: one confirmation at a time, the queue holds %d (%s). Ctrl+C %s.',
            $queue->capacity(),
            config('hotel.queue'),
            $this->option('no-drain') ? 'stops at once' : 'drains, then stops',
        ));

        $worker->run(
            fn (): bool => $this->stopping,
            drain: ! $this->option('no-drain'),
            drainSeconds: (float) $this->option('drain-seconds'),
            say: fn (string $line) => $this->line($line),
        );

        $counts = $queue->counts();
        $this->line('Notification worker stopped.');
        $this->line((string) $counts);
        $this->line($counts->queued === 0 && $counts->inFlight() === 0
            ? 'Nobody was owed an email.'
            : 'accepted == completed + queued: ' . ($counts->inFlight() === 0 ? 'True' : 'False')
                . ($counts->queued > 0 ? " ({$counts->queued} still queued: they are lost if Redis stops)" : ''));

        return self::SUCCESS;
    }
}
