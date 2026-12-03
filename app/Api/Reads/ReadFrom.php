<?php

declare(strict_types=1);

namespace App\Api\Reads;

/**
 * P12: the two databases a read can go to. The primary takes every write and always has the latest
 * answer; the replica copies the primary a moment later and takes the reads that may be a moment old.
 */
enum ReadFrom: string
{
    case Replica = 'replica';
    case Primary = 'primary';
}
