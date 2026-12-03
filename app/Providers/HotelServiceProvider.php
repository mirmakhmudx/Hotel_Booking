<?php

declare(strict_types=1);

namespace App\Providers;

use App\Api\AvailabilityCache;
use App\Api\CountingReservationStore;
use App\Api\KeyValueStore;
use App\Api\LaravelKeyValueStore;
use App\Api\Reads\DatabaseReads;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Api\Saga\BookingSaga;
use App\Api\Saga\HotelWork;
use App\Api\Saga\PostgresSagaLog;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\Internal\BoundedQueue;
use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Notifications\Internal\InMemoryBoundedQueue;
use App\Hotel\Notifications\Internal\NoQueueCounts;
use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Notifications\Internal\Outbox\OutboxNotificationSender;
use App\Hotel\Notifications\Internal\QueuedNotificationSender;
use App\Hotel\Notifications\Internal\RedisBoundedQueue;
use App\Hotel\Notifications\NotificationSender;
use App\Hotel\Payments\CardCompany;
use App\Hotel\Payments\Internal\InMemoryCardCompany;
use App\Hotel\Payments\Internal\PostgresCardCompany;
use App\Hotel\Payments\Internal\SimulatedCardCompany;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\Internal\EloquentReservationStore;
use App\Hotel\Reservations\Internal\PostgresIdempotencyStore;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Rooms\FrontDesk;
use App\Hotel\Rooms\Internal\EloquentFrontDesk;
use App\Hotel\Rooms\Internal\EloquentRoomCatalog;
use App\Hotel\Rooms\RoomCatalog;
use App\Hotel\Support\NullPause;
use App\Hotel\Support\Pause;
use App\Hotel\Support\SleepPause;
use Illuminate\Contracts\Cache\Repository as CacheRepository;
use Illuminate\Contracts\Redis\Factory as RedisFactory;
use Illuminate\Support\Facades\DB;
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
        // P12c: HOTEL_NOTIFICATIONS=outbox (default) writes the note in the booking's own transaction, and
        // `php artisan hotel:outbox` (relay + email service) delivers it. queue = P10's bounded queue.
        $this->app->singleton(NotificationSender::class, fn ($app): NotificationSender => match (true) {
            config('hotel.notifications', 'outbox') === 'outbox' => new OutboxNotificationSender(),
            config('hotel.queue') === 'none' => $app->make(self::DELIVERY),          // inside the request (P09)
            default => new QueuedNotificationSender($app->make(BoundedQueue::class)),
        });
        $this->app->bind(CountingNotificationSender::class, function ($app): CountingNotificationSender {
            $sender = $app->make(NotificationSender::class);

            return $sender instanceof CountingNotificationSender ? $sender : new NoQueueCounts();
        });
        $this->app->bind(NotificationWorker::class, fn ($app): NotificationWorker => new NotificationWorker(
            $app->make(BoundedQueue::class),
            $app->make(self::DELIVERY),
        ));
        // P12c: HOTEL_PAYMENTS=postgres (default: the card company's database) | memory | simulated (always charged).
        $this->app->singleton(CardCompany::class, fn ($app): CardCompany => match ((string) config('hotel.payments', 'postgres')) {
            'memory' => new InMemoryCardCompany(),
            'simulated' => new SimulatedCardCompany(),
            default => new PostgresCardCompany($app->make('db')),
        });
        $this->app->bind(FrontDesk::class, EloquentFrontDesk::class);

        // P12c Step 3: the booking as a saga. One step = one hotel transaction - the reservations, the keys
        // and saga_runs on the default connection; it commits when the step returns, an exception rolls it back.
        $this->app->singleton(BookingSaga::class, fn ($app): BookingSaga => new BookingSaga(
            static fn (\Closure $work): mixed => DB::transaction(fn (): mixed => $work(new HotelWork(
                $app->make(BookingService::class),
                $app->make(IdempotencyStore::class),
                new PostgresSagaLog(),
            ))),
            $app->make(CardCompany::class),
            static function (string $chargeRequest): void {
                // Step 4: the card company has taken the money, and the saga has not written it down yet.
                // SIGKILL stops the process the way a crash does: nothing unwinds, nothing more is sent.
                if (config('hotel.crash_after_charge')) {
                    self::die("HOTEL_CRASH_AFTER_CHARGE: {$chargeRequest} is charged and the run still says room_reserved - stopping now.");
                }
            },
            static function () use ($app): void {
                // The search cache must not decide a booking. A cache that cannot be reached is said and
                // skipped: the answer it could not clear expires by itself within 30 seconds.
                try {
                    $app->make(AvailabilityCache::class)->invalidate();
                } catch (\Throwable) {
                    error_log('Search cache: not cleared - a search can be up to 30 seconds old.');
                }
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

    /** Stops this PHP process the way a crash does (Step 4 and Step 2's switches). */
    public static function die(string $lastWords): never
    {
        PHP_SAPI === 'cli' ? fwrite(STDERR, $lastWords . PHP_EOL) : error_log($lastWords); // artisan serve shows error_log
        function_exists('posix_kill') ? posix_kill(getmypid(), 9) : null;
        exit(1);
    }
}
