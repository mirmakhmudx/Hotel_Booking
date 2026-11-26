<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use RuntimeException;

/**
 * The room was too busy to decide right now, and nothing was saved. The room may still be free.
 * Thrown when the optimistic strategy lost every attempt, when the row lock was not granted within
 * lock_timeout (SQLSTATE 55P03), or when PostgreSQL chose this booking as a deadlock victim (40P01).
 * The HTTP API answers 503 Busy with Retry-After: the guest may simply try again.
 */
final class TooMuchContention extends RuntimeException
{
}
