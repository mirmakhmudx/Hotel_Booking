<?php

declare(strict_types=1);

namespace App\Api\Saga;

/** P12c: saga_runs in an array, for the saga tests. */
final class InMemorySagaLog implements SagaLog
{
    /** @var array<string, SagaRun> */
    private array $runs = [];

    public function start(SagaRun $run): void
    {
        $this->runs[$run->reservationId] = $run;
    }

    public function move(SagaRun $run, string $fromState): bool
    {
        if (($this->runs[$run->reservationId] ?? null)?->state !== $fromState) {
            return false;
        }

        $this->runs[$run->reservationId] = $run;

        return true;
    }

    public function find(string $reservationId): ?SagaRun
    {
        return $this->runs[$reservationId] ?? null;
    }

    public function unfinished(): array
    {
        return array_values(array_filter($this->runs, static fn (SagaRun $run): bool => in_array($run->state, SagaRun::UNFINISHED, true)));
    }
}
