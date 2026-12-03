<?php

declare(strict_types=1);

namespace App\Api\Saga;

use RuntimeException;

/** Another driver moved the run first: its decision is in saga_runs, and this driver stops. */
final class LostRace extends RuntimeException
{
}
