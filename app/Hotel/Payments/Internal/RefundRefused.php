<?php

declare(strict_types=1);

namespace App\Hotel\Payments\Internal;

use RuntimeException;

/** Thrown inside the refund's transaction to roll it back: the card cannot take the money. */
final class RefundRefused extends RuntimeException
{
}
