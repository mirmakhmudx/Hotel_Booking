<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationCounts;
use InvalidArgumentException;

/**
 * A PHP array with a capacity. It lives as long as the PHP process, so it is for the tests and the
 * in-memory demo: under `php artisan serve` every request is a new process and its array is gone
 * when the request ends. The web app uses RedisBoundedQueue.
 */
final class InMemoryBoundedQueue implements BoundedQueue
{
    /** @var list<Confirmation> */
    private array $jobs = [];

    private int $accepted = 0;

    private int $rejected = 0;

    private int $completed = 0;

    public function __construct(private readonly int $capacity = 10)
    {
        if ($capacity < 1) {
            throw new InvalidArgumentException('The capacity must be at least 1.');
        }
    }

    public function offer(Confirmation $confirmation): bool
    {
        if (count($this->jobs) >= $this->capacity) {
            $this->rejected++;

            return false;
        }

        $this->jobs[] = $confirmation;
        $this->accepted++;

        return true;
    }

    public function take(float $timeoutSeconds): ?Confirmation
    {
        // One process, one thing at a time: nothing can arrive while we wait, so we never wait.
        return array_shift($this->jobs);
    }

    public function completed(): void
    {
        $this->completed++;
    }

    public function counts(): NotificationCounts
    {
        return new NotificationCounts($this->accepted, $this->rejected, $this->completed, count($this->jobs));
    }

    public function capacity(): int
    {
        return $this->capacity;
    }

    public function reset(): void
    {
        $this->jobs = [];
        $this->accepted = $this->rejected = $this->completed = 0;
    }
}
