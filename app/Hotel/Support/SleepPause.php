<?php

declare(strict_types=1);

namespace App\Hotel\Support;

/** A real pause between the check and the save: HOTEL_SLOW_STEP seconds. Never leave it on in production. */
final class SleepPause implements Pause
{
    public function __construct(private readonly float $seconds)
    {
    }

    public function wait(): void
    {
        usleep((int) ($this->seconds * 1_000_000));
    }
}
