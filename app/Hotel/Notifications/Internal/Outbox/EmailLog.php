<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal\Outbox;

/** The email service's record of every note it has acted on. */
interface EmailLog
{
    /** True if this note id is new - and is now recorded; false if it was handled before. */
    public function record(int $noteId, string $reservationId): bool;
}
