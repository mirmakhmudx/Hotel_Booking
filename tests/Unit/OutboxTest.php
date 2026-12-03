<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\Internal\Outbox\Delivery;
use App\Hotel\Notifications\Internal\Outbox\EmailLog;
use App\Hotel\Notifications\Internal\Outbox\EmailService;
use App\Hotel\Notifications\Internal\Outbox\Note;
use App\Hotel\Notifications\Internal\Outbox\OutboxRelay;
use App\Hotel\Notifications\Internal\Outbox\OutboxTable;
use App\Hotel\Notifications\Internal\Outbox\Publisher;
use App\Hotel\Notifications\NotificationSender;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/** P12c Step 2: publish first, then mark - and a note handed over twice is one email. */
final class OutboxTest extends TestCase
{
    private const PAYLOAD = '{"reservationId":"R101","guestEmail":"maya@example.com","room":"R7","checkIn":"2026-11-12","checkOut":"2026-11-14"}';

    /** @var list<string> */
    private array $events = [];

    /** @var list<int> */
    private array $published = [];

    /** @var list<int> */
    private array $sent = [];

    public function test_the_relay_publishes_a_note_before_it_marks_it_sent(): void
    {
        [$outbox, $broker] = [$this->outbox(), $this->broker()];

        $this->assertTrue(OutboxRelay::relayOne($outbox, $broker, static function (int $id): void {
        }));
        $this->assertFalse(OutboxRelay::relayOne($outbox, $broker, static function (int $id): void {
        }), 'nothing left to send');

        $this->assertSame(['publish 9001', 'mark 9001'], $this->events);
    }

    public function test_a_relay_that_dies_before_marking_publishes_the_note_again(): void
    {
        [$outbox, $broker] = [$this->outbox(), $this->broker()];

        try {
            OutboxRelay::relayOne($outbox, $broker, static function (int $id): void {
                throw new RuntimeException('crash'); // published, then the process dies
            });
            $this->fail('the crash did not happen');
        } catch (RuntimeException) {
        }
        OutboxRelay::relayOne($outbox, $broker, static function (int $id): void {
        }); // the restarted relay finds it unsent

        $this->assertSame([9001, 9001], $this->published, 'at least once: the note went out twice');
        $this->assertSame([9001], $this->sent);
    }

    public function test_a_note_handed_over_twice_sends_one_email(): void
    {
        $emails = new class implements EmailLog
        {
            /** @var array<int, true> */
            private array $seen = [];

            public function record(int $noteId, string $reservationId): bool
            {
                return isset($this->seen[$noteId]) ? false : ($this->seen[$noteId] = true);
            }
        };
        $sender = new class implements NotificationSender
        {
            public int $sent = 0;

            public function sendConfirmation(Confirmation $confirmation): void
            {
                $this->sent++;
            }
        };
        $note = new Note(9001, Note::CONFIRMED, 'R101', self::PAYLOAD);
        $quiet = static function (string $line): void {
        };

        $first = EmailService::handle(new Delivery('1796038504950-0', $note), $emails, $sender, $quiet);
        $second = EmailService::handle(new Delivery('1796038505152-0', $note), $emails, $sender, $quiet); // same note, a second entry

        $this->assertSame([true, false], [$first, $second]);
        $this->assertSame(1, $sender->sent);
    }

    private function outbox(): OutboxTable
    {
        $test = $this;

        return new class($test) implements OutboxTable
        {
            public function __construct(private readonly OutboxTest $test)
            {
            }

            public function lockNextUnsent(): ?Note
            {
                return in_array(9001, $this->test->sentNotes(), true) ? null : new Note(9001, Note::CONFIRMED, 'R101', '{}');
            }

            public function markSent(int $noteId): void
            {
                $this->test->record("mark {$noteId}", sent: $noteId);
            }
        };
    }

    private function broker(): Publisher
    {
        $test = $this;

        return new class($test) implements Publisher
        {
            public function __construct(private readonly OutboxTest $test)
            {
            }

            public function publish(Note $note): void
            {
                $this->test->record("publish {$note->id}", published: $note->id);
            }
        };
    }

    /** @internal for the list outbox and broker above */
    public function record(string $event, ?int $published = null, ?int $sent = null): void
    {
        $this->events[] = $event;
        $published === null ?: $this->published[] = $published;
        $sent === null ?: $this->sent[] = $sent;
    }

    /** @return list<int> */
    public function sentNotes(): array
    {
        return $this->sent;
    }
}
