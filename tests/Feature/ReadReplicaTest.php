<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Api\Reads\ReadAnswer;
use App\Api\Reads\ReadFrom;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\Internal\InMemoryReservationStore;
use App\Hotel\Rooms\Room;
use Closure;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Illuminate\Testing\TestResponse;
use Tests\TestCase;

/**
 * P12: reads that may be a moment old go to the replica; a guest who has just written reads the
 * primary for five seconds.
 *
 * By default the tests' replica is the primary itself (HOTEL_REPLICA_CONNECTION=pgsql in phpunit.xml):
 * a replica that is never behind, which is what every test before P12 assumes. replicaIsBehind()
 * gives the app a replica that never receives a write - a replica whose replay is paused, as
 * Step 3 pauses the real one with pg_wal_replay_pause().
 */
final class ReadReplicaTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    private const SEARCH = '/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14';

    /** A clock the test moves by hand, in milliseconds since 1970: 12 November 2026, 09:00 UTC. */
    private int $nowMs = 1_794_474_000_000;

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);

        $this->app->instance(ReadYourWrites::class, new ReadYourWrites(fn (): int => $this->nowMs, 5));
    }

    public function test_a_booking_can_be_read_back(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated()->assertJsonPath('id', 'R101');

        $this->read('/reservations/R101')->assertOk()->assertExactJson([
            'id' => 'R101', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14', 'status' => 'Confirmed',
            'specialRequest' => null, 'version' => [], // P12c Step 5 ({} on the wire)
        ]);

        $this->read('/reservations/R999')->assertNotFound()->assertExactJson([
            'title' => 'NotFound', 'status' => 404, 'detail' => 'There is no reservation R999.',
        ]);
    }

    public function test_a_guest_sees_her_own_booking_while_the_replica_is_behind(): void
    {
        $this->replicaIsBehind();
        $booked = $this->postJson('/reservations', self::MAYA);

        $page = $this->read('/reservations/R101', after: $booked);

        $this->assertSame(200, $page->status(), 'in Step 3 this is 404: the replica does not have it yet');
        $this->assertSame('primary', $this->answeredBy($page));
    }

    public function test_someone_who_has_not_written_reads_the_replica(): void
    {
        $this->replicaIsBehind();
        $this->postJson('/reservations', self::MAYA);

        // No cookie: Omar, or Maya on her laptop. The replica answers, and it is truthfully behind.
        $page = $this->read('/reservations/R101');

        $page->assertNotFound();
        $this->assertSame('replica', $this->answeredBy($page));
    }

    public function test_her_reads_go_back_to_the_replica_when_the_window_ends(): void
    {
        $this->replicaIsBehind();
        $booked = $this->postJson('/reservations', self::MAYA);

        $this->nowMs += 4_900;
        $this->assertSame('primary', $this->answeredBy($this->read('/reservations/R101', after: $booked)));

        $this->nowMs += 200; // 5.1 s after the booking: the window has ended
        $this->assertSame('replica', $this->answeredBy($this->read('/reservations/R101', after: $booked)));
    }

    public function test_a_cancel_sets_the_cookie_and_a_search_names_the_database_only_on_a_miss(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated();
        $cancelled = $this->deleteJson('/reservations/R101')->assertNoContent();

        $this->assertNotNull($this->cookieOf($cancelled), 'a cancel is a write too');
        // Her cancel, read straight away: from the primary, and still there as history.
        $page = $this->read('/reservations/R101', after: $cancelled);
        $page->assertOk()->assertJsonPath('status', 'Cancelled');
        $this->assertSame('primary', $this->answeredBy($page));

        $miss = $this->read(self::SEARCH);
        $this->assertSame('replica', $this->answeredBy($miss));

        $hit = $this->read(self::SEARCH); // Redis answered: no database did
        $this->assertFalse($hit->headers->has(ReadAnswer::HEADER));
    }

    public function test_a_stopped_replica_does_not_stop_the_app(): void
    {
        // The real replica connection, on a port where nothing listens: a replica that is stopped.
        config(['hotel.replica_connection' => 'replica', 'database.connections.replica.port' => '1']);
        DB::purge('replica');
        $this->postJson('/reservations', self::MAYA)->assertCreated();

        $page = $this->read('/reservations/R101');

        $page->assertOk()->assertJsonPath('id', 'R101');
        $this->assertSame('primary', $this->answeredBy($page));
        $this->assertSame('primary', $this->answeredBy($this->read(self::SEARCH)));
    }

    /** The replica never receives a write: its own empty store. The primary is the real database. */
    private function replicaIsBehind(): void
    {
        $this->app->instance(Reads::class, new class($this->app) implements Reads
        {
            private readonly InMemoryReservationStore $replica;

            public function __construct(private readonly \Illuminate\Contracts\Container\Container $app)
            {
                $this->replica = new InMemoryReservationStore();
            }

            public function run(ReadFrom $wanted, Closure $work): ReadAnswer
            {
                // A list in memory always answers, so the database asked for is the one that answered.
                $service = $wanted === ReadFrom::Primary
                    ? $this->app->make(BookingService::class)
                    : $this->app->make(BookingService::class, ['store' => $this->replica]);

                return new ReadAnswer($work($service), $wanted);
            }
        });
    }

    /**
     * A GET that sends back the cookie an earlier answer set, the way a browser would. The test's own
     * cookie jar is emptied first, so the only cookie this GET carries is the one taken from $after.
     */
    private function read(string $path, ?TestResponse $after = null): TestResponse
    {
        $this->defaultCookies = [];
        $this->unencryptedCookies = [];
        $cookie = $after === null ? null : $this->cookieOf($after);

        if ($cookie !== null) {
            $this->withUnencryptedCookie(ReadYourWrites::COOKIE, $cookie);
        }

        return $this->withCredentials()->getJson($path); // getJson() sends cookies only "with credentials"
    }

    private function cookieOf(TestResponse $response): ?string
    {
        foreach ($response->baseResponse->headers->getCookies() as $cookie) {
            if ($cookie->getName() === ReadYourWrites::COOKIE) {
                return $cookie->getValue();
            }
        }

        return null;
    }

    private function answeredBy(TestResponse $response): ?string
    {
        return $response->headers->get(ReadAnswer::HEADER);
    }
}
