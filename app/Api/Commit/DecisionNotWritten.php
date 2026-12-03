<?php

declare(strict_types=1);

namespace App\Api\Commit;

use RuntimeException;

/** P12b: every participant promised, and the decision could not be written: a person finishes it. */
final class DecisionNotWritten extends RuntimeException
{
}
