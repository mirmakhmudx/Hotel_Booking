<?php

declare(strict_types=1);

namespace App\Api\Saga;

/** P12c: saga_runs, on the step's own transaction. */
interface SagaLog
{
    public function start(SagaRun $run): void;

    /** The compare-and-set: writes $run only if the stored state is still $fromState. */
    public function move(SagaRun $run, string $fromState): bool;

    public function find(string $reservationId): ?SagaRun;

    /** @return list<SagaRun> */
    public function unfinished(): array;
}
