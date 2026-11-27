<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationCounts;
use Carbon\CarbonImmutable;
use Illuminate\Redis\Connections\Connection;
use InvalidArgumentException;

/**
 * The web app's queue: a Redis list, shared by every request process and by the worker process.
 *
 * Why Redis and not a PHP array: `php artisan serve` runs every request in a new PHP process, so
 * nothing in PHP memory outlives the request that put it there (the same reason GET /stats keeps its
 * counters in the cache store). Redis is still memory: docker-compose.yml starts it without saving
 * to disk, so a Redis restart loses everything queued, exactly like the in-memory queue of the
 * activity sheet loses it when its process dies (docs/queue-trace.md, "What this design still loses").
 *
 * The bound is checked and the job pushed in ONE Lua script, so two requests can never both see
 * "9 of 10" and push the 11th. The same script counts accepted or rejected, so the books and the
 * queue cannot disagree.
 */
final class RedisBoundedQueue implements BoundedQueue
{
    private const OFFER = <<<'LUA'
        if redis.call('LLEN', KEYS[1]) < tonumber(ARGV[2]) then
            redis.call('RPUSH', KEYS[1], ARGV[1])
            redis.call('HINCRBY', KEYS[2], 'accepted', 1)
            return 1
        end
        redis.call('HINCRBY', KEYS[2], 'rejected', 1)
        return 0
        LUA;

    public function __construct(
        private readonly Connection $redis,
        private readonly int $capacity = 10,
        private readonly string $name = 'hotel:notifications',
    ) {
        if ($capacity < 1) {
            throw new InvalidArgumentException('The capacity must be at least 1.');
        }
    }

    public function offer(Confirmation $confirmation): bool
    {
        return (int) $this->redis->eval(self::OFFER, 2, $this->jobsKey(), $this->countsKey(), $this->encode($confirmation), (string) $this->capacity) === 1;
    }

    public function take(float $timeoutSeconds): ?Confirmation
    {
        if ($timeoutSeconds <= 0) {
            $payload = $this->redis->command('lpop', [$this->jobsKey()]);

            return is_string($payload) ? $this->decode($payload) : null;
        }

        // BLPOP waits on the Redis side, so an empty queue costs no polling. Whole seconds: the
        // phpredis extension refuses a fractional timeout (predis would accept one).
        $popped = $this->redis->command('blpop', [$this->jobsKey(), max(1, (int) ceil($timeoutSeconds))]);

        return is_array($popped) && isset($popped[1]) ? $this->decode((string) $popped[1]) : null;
    }

    public function completed(): void
    {
        $this->redis->command('hincrby', [$this->countsKey(), 'completed', 1]);
    }

    public function counts(): NotificationCounts
    {
        $counts = (array) $this->redis->command('hgetall', [$this->countsKey()]);

        return new NotificationCounts(
            (int) ($counts['accepted'] ?? 0),
            (int) ($counts['rejected'] ?? 0),
            (int) ($counts['completed'] ?? 0),
            (int) $this->redis->command('llen', [$this->jobsKey()]),
        );
    }

    public function capacity(): int
    {
        return $this->capacity;
    }

    public function reset(): void
    {
        $this->redis->command('del', [$this->jobsKey(), $this->countsKey()]);
    }

    private function jobsKey(): string
    {
        return $this->name . ':jobs';
    }

    private function countsKey(): string
    {
        return $this->name . ':counts';
    }

    private function encode(Confirmation $confirmation): string
    {
        return (string) json_encode([
            'reservationId' => $confirmation->reservationId,
            'guestEmail' => $confirmation->guestEmail,
            'roomNumber' => $confirmation->roomNumber,
            'checkIn' => $confirmation->checkIn->toDateString(),
            'checkOut' => $confirmation->checkOut->toDateString(),
        ], JSON_THROW_ON_ERROR);
    }

    private function decode(string $payload): Confirmation
    {
        $job = json_decode($payload, true, 4, JSON_THROW_ON_ERROR);

        return new Confirmation(
            (string) $job['reservationId'],
            (string) $job['guestEmail'],
            (string) $job['roomNumber'],
            CarbonImmutable::parse((string) $job['checkIn']),
            CarbonImmutable::parse((string) $job['checkOut']),
        );
    }
}
