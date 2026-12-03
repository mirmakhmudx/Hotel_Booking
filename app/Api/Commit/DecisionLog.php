<?php

declare(strict_types=1);

namespace App\Api\Commit;

/** P12b: the coordinator's notebook - the decisions table. */
interface DecisionLog
{
    /** Writes and commits the decision ('commit' or 'abort') for one job. False when it may not be written. */
    public function write(string $job, string $decision): bool;
}
