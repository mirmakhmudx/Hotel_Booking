<?php

declare(strict_types=1);

namespace App\Broker;

use App\Hotel\Notifications\Note;
use Illuminate\Redis\Connections\Connection;
use RuntimeException;

/**
 * P12c Step 2: the message broker - a Redis Stream on the broker Redis (bin/broker.sh, port 6381; the
 * broker service in docker-compose.yml). Publish, read and acknowledge, and nothing else: the only file
 * that knows the broker is Redis.
 *
 * A stream is a log with acknowledgements. Every note published stays in it; a reader is handed the
 * notes it has not been handed yet; and a note handed over but never acknowledged is handed back when the
 * same reader asks again from the start - which is what saves an email whose reader was killed.
 */
final class RedisStreamBroker implements Publisher
{
    public const STREAM = 'notes';

    public const GROUP = 'email';   // one group per kind of reader; today the email service is the only one

    public const CONSUMER = 'hotel'; // a fixed name: after a restart this reader is handed back what it never acknowledged

    public function __construct(private readonly Connection $redis)
    {
    }

    public function ensureGroup(): void
    {
        // From id 0, so notes published before the email service first started are read too. The group
        // already existing is the normal case after the first start.
        $this->raw(['XGROUP', 'CREATE', self::STREAM, self::GROUP, '0', 'MKSTREAM'], allowError: 'BUSYGROUP');
    }

    public function publish(Note $note): void
    {
        // With appendfsync always, XADD answers only once the note is on the broker's disk.
        $this->raw(['XADD', self::STREAM, '*', 'note', (string) $note->id, 'event', $note->event,
            'reservation', $note->reservationId, 'payload', $note->payload]);
    }

    /** @return list<Delivery> this reader's own unacknowledged notes first (id 0), then new ones (">") */
    public function read(): array
    {
        foreach (['0', '>'] as $start) {
            $answer = $this->raw(['XREADGROUP', 'GROUP', self::GROUP, self::CONSUMER, 'COUNT', '10', 'STREAMS', self::STREAM, $start]);
            $deliveries = [];

            foreach ((array) $answer as $stream) {
                foreach ((array) ($stream[1] ?? []) as $entry) {
                    if (! is_array($entry[1] ?? null) || $entry[1] === []) {
                        continue; // an entry trimmed away: nothing to deliver
                    }

                    $fields = [];
                    for ($i = 0; $i + 1 < count($entry[1]); $i += 2) {
                        $fields[$entry[1][$i]] = $entry[1][$i + 1];
                    }

                    $deliveries[] = new Delivery((string) $entry[0], new Note((int) $fields['note'], $fields['event'], $fields['reservation'], $fields['payload']));
                }
            }

            if ($deliveries !== []) {
                return $deliveries;
            }
        }

        return [];
    }

    public function acknowledge(Delivery $delivery): void
    {
        $this->raw(['XACK', self::STREAM, self::GROUP, $delivery->entryId]);
    }

    /** How many entries the stream holds - a note published twice counts twice (XLEN). */
    public function length(): int
    {
        return (int) $this->raw(['XLEN', self::STREAM]);
    }

    /** Throws the stream and its group away (the tests start from an empty broker). */
    public function forget(): void
    {
        $this->raw(['DEL', self::STREAM]);
    }

    /** After any error: drop the connection, so a broker that was restarted is simply connected to afresh. */
    public function reconnect(): void
    {
        try {
            $this->redis->disconnect();
        } catch (\Throwable) {
            // already gone
        }
    }

    /** @param  list<string>  $command */
    private function raw(array $command, ?string $allowError = null): mixed
    {
        $client = $this->redis->client();
        $error = false;

        if (method_exists($client, 'executeRaw')) {        // predis (REDIS_CLIENT=predis)
            $answer = $client->executeRaw($command, $error);
        } else {                                           // phpredis
            try {
                $answer = $client->rawCommand(...$command);
            } catch (\RedisException $failure) {
                [$answer, $error] = [$failure->getMessage(), true];
            }
        }

        if ($error && ($allowError === null || ! str_contains((string) $answer, $allowError))) {
            throw new RuntimeException('The broker refused ' . $command[0] . ': ' . $answer);
        }

        return $answer;
    }
}
