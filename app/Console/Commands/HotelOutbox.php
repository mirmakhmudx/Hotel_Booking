<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Hotel\Notifications\Internal\Outbox\EmailService;
use App\Hotel\Notifications\Internal\Outbox\OutboxRelay;
use App\Hotel\Notifications\Internal\Outbox\PostgresEmailLog;
use App\Hotel\Notifications\Internal\Outbox\PostgresOutbox;
use App\Hotel\Notifications\Internal\Outbox\RedisStreamBroker;
use App\Providers\HotelServiceProvider;
use Illuminate\Console\Command;
use Illuminate\Contracts\Redis\Factory as RedisFactory;
use Illuminate\Database\Connection;
use Illuminate\Support\Facades\DB;
use Throwable;

/**
 * P12c Step 2: the relay and the email service, in one loop of their own - the Laravel version of the
 * two threads the sheet starts inside the app (`php artisan serve` cannot run a background loop).
 *
 *   relay           take the oldest unsent note (FOR UPDATE SKIP LOCKED), publish it to the broker, then mark it sent
 *   email service   read the broker, skip a note id already in `emails`, send the email, then acknowledge
 *
 * Each has its own connections - to the hotel database and to the broker. An error is said once, and the
 * loop simply tries again every second until it works.
 */
final class HotelOutbox extends Command
{
    protected $signature = 'hotel:outbox {--once : one pass of each, then stop (the tests)}';

    protected $description = 'P12c: the outbox relay and the email service - delivers every confirmation note';

    private bool $relayFailing = false;

    private bool $emailsFailing = false;

    private bool $groupReady = false;

    public function handle(RedisFactory $redis): int
    {
        $relayDb = $this->ownConnection('outbox_relay');
        $emailDb = $this->ownConnection('outbox_emails');
        $relayBroker = new RedisStreamBroker($redis->connection('broker'));
        $emailBroker = new RedisStreamBroker($redis->connection('broker'));
        $sender = $this->laravel->make(HotelServiceProvider::DELIVERY);
        $say = fn (string $line) => $this->line($line);
        $beforeMark = static function (int $noteId): void {
            // Step 2: the relay dies after the broker has the note and before the outbox says so.
            if (config('hotel.crash_before_mark')) {
                HotelServiceProvider::die("HOTEL_CRASH_BEFORE_MARK: note {$noteId} is published and not marked sent - stopping now.");
            }
        };

        $this->info('hotel:outbox: relay and email service running (Ctrl+C to stop).');

        do {
            $published = $this->relayPass($relayDb, $relayBroker, $beforeMark);
            $handled = $this->emailPass($emailDb, $emailBroker, $sender, $say);

            if ($this->option('once')) {
                return self::SUCCESS;
            }

            if ($this->relayFailing || $this->emailsFailing) {
                sleep(1);
            } elseif (! $published && $handled === 0) {
                usleep(200_000); // nothing to do; after a note, look again at once
            }
        } while (true);
    }

    private function relayPass(Connection $db, RedisStreamBroker $broker, \Closure $beforeMark): bool
    {
        try {
            $published = $db->transaction(fn (): bool => OutboxRelay::relayOne(new PostgresOutbox($db), $broker, $beforeMark));
        } catch (Throwable $error) {
            if (! $this->relayFailing) {
                $this->warn('Relay: ' . self::describe($error) . ' - trying again every second.');
            }
            $this->relayFailing = true;
            $broker->reconnect();

            return false;
        }

        if ($this->relayFailing) {
            $this->info('Relay: publishing again.');
            $this->relayFailing = false;
        }

        return $published;
    }

    private function emailPass(Connection $db, RedisStreamBroker $broker, mixed $sender, \Closure $say): int
    {
        $handled = 0;

        try {
            if (! $this->groupReady) {
                $broker->ensureGroup();
                $this->groupReady = true;
            }

            foreach ($broker->read() as $delivery) {
                $db->transaction(fn () => EmailService::handle($delivery, new PostgresEmailLog($db), $sender, $say));
                // Acknowledged only after the commit. Killed before this line, the note stays pending with the
                // broker and is handed back after the restart - and the emails table, not the broker, decides
                // whether that means a second email.
                $broker->acknowledge($delivery);
                $handled++;
            }
        } catch (Throwable $error) {
            if (! $this->emailsFailing) {
                $this->warn('Email service: ' . self::describe($error) . ' - trying again every second.');
            }
            $this->emailsFailing = true;
            $this->groupReady = false;
            $broker->reconnect();

            return $handled;
        }

        if ($this->emailsFailing) {
            $this->info('Email service: reading again.');
            $this->emailsFailing = false;
        }

        return $handled;
    }

    /** A connection of its own to the hotel database, so it never waits behind somebody else's transaction. */
    private function ownConnection(string $name): Connection
    {
        config(["database.connections.{$name}" => config('database.connections.' . config('database.default'))]);

        return DB::connection($name);
    }

    private static function describe(Throwable $error): string
    {
        $message = strtok($error->getMessage(), "\n") ?: $error::class;

        $brokerDown = $error instanceof \Predis\Connection\ConnectionException || $error instanceof \RedisException
            || str_contains($message, 'tcp://') || str_contains($message, 'Connection refused') || str_contains($message, 'went away');

        return $brokerDown ? 'the broker did not answer' : $message;
    }
}
