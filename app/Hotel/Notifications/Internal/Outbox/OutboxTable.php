<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal\Outbox;

/** The relay's view of the outbox for one pass: one transaction, one note. */
interface OutboxTable
{
    public function lockNextUnsent(): ?Note;

    public function markSent(int $noteId): void;
}
