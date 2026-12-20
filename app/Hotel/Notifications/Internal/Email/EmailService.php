<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal\Email;

use App\Broker\Delivery;
use App\Hotel\Notifications\NotificationSender;
use Closure;

/** P12c Step 2: the email service - skip a note it has handled, send, then acknowledge. */
final class EmailService
{
    /**
     * Sends the note's email unless this note was handled before. True if an email went out.
     *
     * The note id decides, not the broker's entry id: a note the relay published twice arrives as two
     * entries with one note id, and must still be one email.
     *
     * @param  Closure(string): void  $say
     */
    public static function handle(Delivery $delivery, EmailLog $emails, NotificationSender $sender, Closure $say): bool
    {
        $note = $delivery->note;

        if (! $emails->record($note->id, $note->reservationId)) {
            $say("Note {$note->id} again: already handled, no second email.");

            return false;
        }

        $sender->sendConfirmation($note->confirmation());
        $say("Email for {$note->reservationId} sent (note {$note->id}).");

        return true;
    }
}
