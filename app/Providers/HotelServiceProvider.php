<?php

declare(strict_types=1);

namespace App\Providers;

use App\Api\AvailabilityCache;
use App\Api\Commit\PostgresDecisionLog;
use App\Api\Commit\TwoPhaseCommit;
use App\Api\CountingReservationStore;
use App\Api\KeyValueStore;
use App\Api\LaravelKeyValueStore;
use App\Api\Reads\DatabaseReads;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\Internal\BoundedQueue;
use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Notifications\Internal\InMemoryBoundedQueue;
use App\Hotel\Notifications\Internal\NoQueueCounts;
use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Notifications\Internal\QueuedNotificationSender;
use App\Hotel\Notifications\Internal\RedisBoundedQueue;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Payments\Internal\InMemoryPaymentService;
use App\Hotel\Payments\Internal\PostgresPaymentService;
use App\Hotel\Payments\Internal\SimulatedPaymentService;
use App\Hotel\Payments\PaymentService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\Internal\EloquentReservationStore;
use App\Hotel\Reservations\Internal\PostgresIdempotencyStore;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Rooms\Internal\EloquentRoomCatalog;
use App\Hotel\Rooms\RoomCatalog;
use App\Hotel\Support\NullPause;
use App\Hotel\Support\Pause;
use App\Hotel\Support\SleepPause;
use Illuminate\Contracts\Cache\Repository as CacheRepository;
use Illuminate\Contracts\Redis\Factory as RedisFactory;
use Illuminate\Support\ServiceProvider;

/**
 * The wiring: the one place that chooses the real (internal) classes behind each public contract.
 * To switch to SMS, or to another store, only this file changes.
 */
final class HotelServiceProvider extends ServiceProvider
{
    /** The container name of the sender that really delivers (the worker uses it, or the request when HOTEL_QUEUE=none). */
    public const DELIVERY = 'hotel.notifications.delivery';

    public function register(): void
    {
        // P08: every question to the database is counted for GET /stats (the decorator wraps the real store).
        $this->app->bind(ReservationStore::class, fn ($app): ReservationStore => new CountingReservationStore(
            $app->make(EloquentReservationStore::class),
            $app->make(Stats::class),
        ));
        $this->app->bind(RoomCatalog::class, EloquentRoomCatalog::class);
        // P11: the idempotency keys live in PostgreSQL, on the reservations' connection and transaction.
        $this->app->bind(IdempotencyStore::class, PostgresIdempotencyStore::class);
        // The channel that really delivers a confirmation. Switch to SMS: change this one line.
        $this->app->singleton(self::DELIVERY, fn (): NotificationSender => new EmailNotificationSender((float) config('hotel.email_seconds', 0)));

        // P10: the booking hands its confirmation to a bounded queue; `php artisan hotel:notifications` sends it.
        $this->app->singleton(BoundedQueue::class, fn ($app): BoundedQueue => match ((string) config('hotel.queue', 'redis')) {
            'memory' => new InMemoryBoundedQueue((int) config('hotel.queue_capacity', 10)),
            default => new RedisBoundedQueue($app->make(RedisFactory::class)->connection(), (int) config('hotel.queue_capacity', 10)),
        });
        $this->app->singleton(NotificationSender::class, fn ($app): NotificationSender => config('hotel.queue') === 'none'
            ? $app->make(self::DELIVERY)                               // inside the request (P09)
            : new QueuedNotificationSender($app->make(BoundedQueue::class)));
        $this->app->bind(CountingNotificationSender::class, function ($app): CountingNotificationSender {
            $sender = $app->make(NotificationSender::class);

            return $sender instanceof CountingNotificationSender ? $sender : new NoQueueCounts();
        });
        $this->app->bind(NotificationWorker::class, fn ($app): NotificationWorker => new NotificationWorker(
            $app->make(BoundedQueue::class),
            $app->make(self::DELIVERY),
        ));
        // P12b: HOTEL_PAYMENTS=postgres (default) | memory | simulated. One per process: the PostgreSQL one
        // keeps nothing between requests - its transaction lives on the `payments` connection.
        $this->app->singleton(PaymentService::class, fn ($app): PaymentService => match ((string) config('hotel.payments', 'postgres')) {
            'memory' => new InMemoryPaymentService(),
            'simulated' => new SimulatedPaymentService(),
            default => new PostgresPaymentService($app->make('db')),
        });

        // P12b: the coordinator's own connections, one per database - copies of the request's ones under
        // another name. COMMIT PREPARED may not run inside a transaction, and the decision must be committed
        // on its own, before anybody is told; neither may wait behind a request's open transaction.
        config([
            'database.connections.hotel_commits' => config('database.connections.' . config('database.default')),
            'database.connections.payments_commits' => config('database.connections.payments'),
        ]);
        $this->app->singleton(TwoPhaseCommit::class, fn ($app): TwoPhaseCommit => new TwoPhaseCommit(
            new PostgresDecisionLog($app->make('db')->connection('hotel_commits')),
            static function (string $job): void {
                // Step 5: the coordinator dies after the decision is written and before anybody is told.
                // SIGKILL stops the process the way a crash does: nothing unwinds, nothing more is sent.
                if (! config('hotel.crash_between_phases')) {
                    return;
                }

                error_log("HOTEL_CRASH_BETWEEN_PHASES: booking-{$job} and payment-{$job} are prepared and the decision "
                    . 'is written; stopping before either database is told.');
                function_exists('posix_kill') ? posix_kill(getmypid(), 9) : exit(1);
            },
        ));
        $this->app->bind(Pause::class, fn (): Pause => (float) config("hotel.slow_step", 0) > 0 ? new SleepPause((float) config("hotel.slow_step")) : new NullPause());
        // P09: HOTEL_CONCURRENCY=unprotected|atomic|optimistic|lock (default lock)
        $this->app->bind(ConcurrencyStrategy::class, fn (): ConcurrencyStrategy => ConcurrencyStrategy::from((string) config('hotel.concurrency', 'lock')));

        // P08: the cache and the counters live in Laravel's cache store (CACHE_STORE in .env).
        $this->app->singleton(KeyValueStore::class, fn ($app): KeyValueStore => new LaravelKeyValueStore($app->make(CacheRepository::class)));
        $this->app->singleton(Stats::class);
        $this->app->singleton(AvailabilityCache::class);

        // P12: reads that may be a moment old go to the replica; a guest who has just written reads the
        // primary for HOTEL_READ_YOUR_WRITES_SECONDS (default 5).
        $this->app->singleton(Reads::class, fn ($app): Reads => new DatabaseReads(
            $app,
            $app->make('db'),
            (string) config('database.default'),
            (string) config('hotel.replica_connection', 'replica'),
        ));
        $this->app->singleton(ReadYourWrites::class, fn (): ReadYourWrites => ReadYourWrites::systemClock((int) config('hotel.read_your_writes_seconds', 5)));
    }
}
