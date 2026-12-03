<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal\Outbox;

interface Publisher
{
    /** Returns only once the broker has the note (on disk, with appendfsync always). */
    public function publish(Note $note): void;
}
