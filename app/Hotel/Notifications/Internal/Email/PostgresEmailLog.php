<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal\Email;

use Illuminate\Database\Connection;

/** notifications.emails - Notifications' own schema (P14) - inside one transaction of the email service's own connection. */
final class PostgresEmailLog implements EmailLog
{
    public function __construct(private readonly Connection $db)
    {
    }

    public function record(int $noteId, string $reservationId): bool
    {
        // The primary key answers: a row comes back only if this note id was not there yet.
        return $this->db->select(
            'INSERT INTO notifications.emails (note_id, reservation_id) VALUES (?, ?) ON CONFLICT (note_id) DO NOTHING RETURNING note_id',
            [$noteId, $reservationId],
        ) !== [];
    }
}
