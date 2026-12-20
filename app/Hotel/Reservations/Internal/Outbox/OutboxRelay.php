<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal\Outbox;

use App\Broker\Publisher;
use App\Hotel\Notifications\Note;
use Closure;

/** P12c Step 2: the relay - publish first, then mark. */
final class OutboxRelay
{
    /**
     * Publishes the oldest unsent note, then marks it sent. False when there was none.
     *
     * The order is the whole point. Marking first and crashing would lose the note for ever; publishing
     * first and crashing only sends it twice - and the email service skips a note it has already handled.
     * $beforeMark is where Step 2's crash switch stops the worker.
     *
     * @param  Closure(int): void  $beforeMark
     */
    public static function relayOne(OutboxTable $outbox, Publisher $broker, Closure $beforeMark): bool
    {
        $note = $outbox->lockNextUnsent();

        if ($note === null) {
            return false;
        }

        $broker->publish($note);     // 1. tell the broker
        $beforeMark($note->id);
        $outbox->markSent($note->id); // 2. only then write down that it was told

        return true;
    }
}
