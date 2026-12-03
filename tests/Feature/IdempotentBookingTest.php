<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use RuntimeException;
use Tests\TestCase;

/** P11: a booking that is sent twice is made once, and a reused key is reported, not guessed at. */
final class IdempotentBookingTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = [
        'guestName' => 'Maya',
        'guestEmail' => 'maya@example.com',
        'room' => 'R7',
        'checkIn' => '2026-11-12',
        'checkOut' => '2026-11-14',
    ];

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
    }

    /** Step 1: the reply was lost and the phone retries. Before P11 the retry got 409 for Maya's own room. */
    public function test_the_same_key_twice_makes_one_booking_and_returns_the_same_id(): void
    {
        $first = $this->booking('k-7f3a', self::MAYA);
        $retry = $this->booking('k-7f3a', self::MAYA); // the phone never saw $first

        $first->assertStatus(201)->assertExactJson(['id' => 'R101', 'status' => 'Confirmed', 'notificationFailed' => false]);
        $retry->assertStatus(201);
        $this->assertSame($first->getContent(), $retry->getContent(), 'the retry is answered byte for byte like the first attempt');
        $this->assertSame(1, Reservation::query()->count(), 'the retry did not book again');
    }

    /** Step 5: the same key on a different request is a client bug: say so with 422. */
    public function test_a_key_reused_for_a_different_request_is_refused_with_422(): void
    {
        $this->booking('k-7f3a', self::MAYA)->assertStatus(201);

        $this->booking('k-7f3a', ['room' => 'R8'] + self::MAYA)
            ->assertStatus(422)
            ->assertExactJson([
                'title' => 'IdempotencyKeyReused',
                'status' => 422,
                'detail' => 'This key was used for a different request.',
            ]);

        $this->assertSame(1, Reservation::query()->count(), 'R8 was not booked');
    }

    /** The mechanism must not stop ordinary bookings: two intentions, two keys, two bookings. */
    public function test_two_different_keys_make_two_bookings(): void
    {
        $this->booking('k-1', self::MAYA)->assertStatus(201)->assertJsonPath('id', 'R101');
        $this->booking('k-2', ['room' => 'R8'] + self::MAYA)->assertStatus(201)->assertJsonPath('id', 'R102');

        $this->assertSame(2, Reservation::query()->count());
    }

    /** A refused booking rolls the key back with it, so the same key is free to try again later. */
    public function test_a_refused_booking_leaves_no_key_behind(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertStatus(201); // no key: P10's path, unchanged

        $omar = ['guestName' => 'Omar', 'guestEmail' => 'omar@example.com', 'checkIn' => '2026-11-13', 'checkOut' => '2026-11-15'] + self::MAYA;
        $this->booking('k-omar', $omar)->assertStatus(409)->assertJsonPath('title', 'Unavailable');
        $this->assertSame(0, DB::table('idempotency_keys')->count(), 'the 409 rolled the key back');

        $this->deleteJson('/reservations/R101')->assertNoContent();
        $this->booking('k-omar', $omar)->assertStatus(201)->assertJsonPath('id', 'R102');
        $this->assertSame(1, DB::table('idempotency_keys')->where('reservation_id', 'R102')->count());
    }

    /**
     * Two attempts with the same key at the same moment, in two PHP processes with two connections, and a
     * slow booking (HOTEL_SLOW_STEP=0.3) so the second arrives while the first transaction is still open.
     * The second waits at the key's primary key, then answers like any retry: one booking, two equal 201s.
     */
    public function test_two_simultaneous_attempts_with_one_key_make_one_booking(): void
    {
        $answers = $this->twoProcessesAtOnce('k-same-moment', self::MAYA);

        // P12c: the first one's hold commits at once, so the second finds the key - and, if the saga is still
        // charging, is told 409 BookingInProgress (send it again in a moment) instead of waiting as in P11.
        sort($answers);
        $this->assertSame('201 {"id":"R101","status":"Confirmed","notificationFailed":false}', $answers[0]);
        $this->assertContains($answers[1], [
            '201 {"id":"R101","status":"Confirmed","notificationFailed":false}',
            '409 {"title":"BookingInProgress","status":409,"detail":"This booking is still being made. Send the same request again in a moment."}',
        ]);
        $this->assertSame(1, Reservation::query()->count());
    }

    private function booking(string $key, array $body): \Illuminate\Testing\TestResponse
    {
        return $this->postJson('/reservations', $body, ['Idempotency-Key' => $key]);
    }

    /** @return list<string> "status body" of each process, in the order they were started */
    private function twoProcessesAtOnce(string $key, array $body): array
    {
        $env = array_merge(getenv(), [
            'APP_ENV' => 'testing',
            'DB_CONNECTION' => 'pgsql',
            'DB_DATABASE' => (string) config('database.connections.pgsql.database'),
            'CACHE_STORE' => 'array',
            'SESSION_DRIVER' => 'array',
            'QUEUE_CONNECTION' => 'sync',
            'HOTEL_QUEUE' => 'memory',
            'HOTEL_SLOW_STEP' => '0.3',
        ]);
        $command = [PHP_BINARY, base_path('artisan'), 'hotel:post-booking', $key,
            $body['guestName'], $body['guestEmail'], $body['room'], $body['checkIn'], $body['checkOut']];

        $children = [];
        for ($i = 0; $i < 2; $i++) {
            $process = proc_open($command, [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, base_path(), $env);
            if (! is_resource($process)) {
                throw new RuntimeException('Could not start a PHP process.');
            }
            $children[] = ['process' => $process, 'pipes' => $pipes];
        }

        foreach ($children as $child) {
            if (trim((string) fgets($child['pipes'][1])) !== 'READY') {
                throw new RuntimeException('A booking process did not start: ' . stream_get_contents($child['pipes'][2]));
            }
        }
        foreach ($children as $child) { // the starting gun
            fwrite($child['pipes'][0], "go\n");
            fclose($child['pipes'][0]);
        }

        $answers = [];
        foreach ($children as $child) {
            $output = (string) stream_get_contents($child['pipes'][1]);
            $errors = (string) stream_get_contents($child['pipes'][2]);
            fclose($child['pipes'][1]);
            fclose($child['pipes'][2]);
            proc_close($child['process']);
            $answers[] = preg_match('/^RESULT (.+)$/m', $output, $match) === 1 ? trim($match[1]) : 'Error: ' . $errors . $output;
        }

        return $answers;
    }
}
