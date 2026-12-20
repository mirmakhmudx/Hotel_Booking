<?php

declare(strict_types=1);

namespace App\Broker;

use App\Hotel\Notifications\Note;

interface Publisher
{
    /** Returns only once the broker has the note (on disk, with appendfsync always). */
    public function publish(Note $note): void;
}
