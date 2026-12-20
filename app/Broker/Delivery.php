<?php

declare(strict_types=1);

namespace App\Broker;

use App\Hotel\Notifications\Note;

/**
 * One note as the broker handed it over. $entryId is the broker's id for this copy: a note published
 * twice is two entries carrying the same note id.
 */
final readonly class Delivery
{
    public function __construct(
        public string $entryId,
        public Note $note,
    ) {
    }
}
