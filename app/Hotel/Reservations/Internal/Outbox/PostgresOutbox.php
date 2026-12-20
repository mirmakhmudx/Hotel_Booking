<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal\Outbox;

use App\Hotel\Notifications\Note;
use Illuminate\Database\Connection;

/** The outbox table, inside one transaction of the relay's own connection. */
final class PostgresOutbox implements OutboxTable
{
    public function __construct(private readonly Connection $db)
    {
    }

    public function lockNextUnsent(): ?Note
    {
        // FOR UPDATE SKIP LOCKED: the row stays locked until this pass commits, and a second relay (a
        // second worker) skips it instead of publishing it at the same moment.
        $row = $this->db->selectOne(
            'SELECT id, event, reservation_id, payload::text AS payload FROM outbox WHERE NOT sent ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED',
        );

        return $row === null ? null : new Note((int) $row->id, $row->event, $row->reservation_id, $row->payload);
    }

    public function markSent(int $noteId): void
    {
        $this->db->update('UPDATE outbox SET sent = true WHERE id = ?', [$noteId]);
    }
}
