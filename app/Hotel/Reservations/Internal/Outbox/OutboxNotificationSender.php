<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal\Outbox;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\Note;
use App\Hotel\Notifications\NotificationSender;
use Illuminate\Support\Facades\DB;

/**
 * P12c Step 2: keeps the NotificationSender promise by writing a row, not by sending anything.
 *
 * It writes on the default connection - the booking's own transaction - so the note and the booking
 * commit together or not at all. There is no try/catch here on purpose: a note that cannot be written
 * must fail the booking, or the booking would commit with nothing remembering that an email is owed.
 */
final class OutboxNotificationSender implements NotificationSender
{
    public function sendConfirmation(Confirmation $confirmation): void
    {
        DB::insert(
            'INSERT INTO outbox (event, reservation_id, payload) VALUES (?, ?, CAST(? AS jsonb))',
            [Note::CONFIRMED, $confirmation->reservationId, Note::payloadOf($confirmation)],
        );
    }
}
