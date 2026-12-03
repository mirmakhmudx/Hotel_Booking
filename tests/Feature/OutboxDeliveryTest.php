<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Notifications\Internal\Outbox\RedisStreamBroker;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Redis;
use Tests\TestCase;
use Throwable;

/**
 * P12c Step 2 end to end: the note is written with the booking, `hotel:outbox` publishes it to the broker
 * (bin/broker.sh, port 6381) and emails it once. Skipped when the broker is not running.
 */
final class OutboxDeliveryTest extends TestCase
{
    use DatabaseTruncation;

    protected function setUp(): void
    {
        parent::setUp();

        try {
            (new RedisStreamBroker(Redis::connection('broker')))->forget();
        } catch (Throwable $error) {
            $this->markTestSkipped('The broker is not running (bash bin/broker.sh start): ' . strtok($error->getMessage(), "\n"));
        }

        Room::create(['number' => 'R7', 'type' => 'Standard']);
    }

    public function test_the_note_is_published_marked_and_emailed_once_even_when_it_is_published_twice(): void
    {
        $this->postJson('/reservations', ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7',
            'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'])->assertCreated();

        $this->artisan('hotel:outbox', ['--once' => true])->expectsOutputToContain('Email for R101 sent (note 9001).')->assertExitCode(0);
        $this->assertTrue((bool) DB::table('outbox')->where('id', 9001)->value('sent'));

        // The relay died before marking it: the note is unsent again, and goes out a second time.
        DB::table('outbox')->where('id', 9001)->update(['sent' => false]);
        $this->artisan('hotel:outbox', ['--once' => true])->expectsOutputToContain('Note 9001 again: already handled, no second email.')->assertExitCode(0);

        $this->assertSame([9001], DB::table('emails')->pluck('note_id')->map(fn ($id): int => (int) $id)->all());
        $this->assertSame(2, (new RedisStreamBroker(Redis::connection('broker')))->length(), 'the stream has note 9001 twice');
    }
}
