<?php

declare(strict_types=1);

namespace App\Api\Commit;

/** P12b: how a two-phase commit ended. */
enum Outcome: string
{
    case Committed = 'committed';
    case Aborted = 'aborted';
}
