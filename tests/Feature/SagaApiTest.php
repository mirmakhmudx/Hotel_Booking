<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Api\Saga\BookingSaga;
use App\Api\Saga\HotelWork;
use App\Api\Saga\PostgresSagaLog;
use App\Hotel\Payments\CardCompany;
use App\Hotel\Payments\Internal\InMemoryCardCompany;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Closure;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use RuntimeException;
use Tests\TestCase;

/** P12c Step 3-4 over HTTP: the saga's answers, and a repeat while a booking is unfinished. */
final class SagaApiTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    private InMemoryCardCompany $card;

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
        $this->card = new InMemoryCardCompany();
        $this->app->instance(CardCompany::class, $this->card);
    }

    public function test_a_booking_ends_done_and_writes_its_confirmation_in_the_outbox(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated()->assertExactJson(['id' => 'R101', 'status' => 'Confirmed', 'notificationFailed' => false]);

        $this->assertSame([['R101', 'done', 'c-R101', 'Booked']], $this->runs());
        $this->assertSame(['c-R101' => ['charge', 24000]], $this->card->charges);
        $this->assertSame([[9001, 'BookingConfirmed', 'R101', false]], DB::table('outbox')->get()
            ->map(fn ($row): array => [(int) $row->id, $row->event, $row->reservation_id, (bool) $row->sent])->all());
    }

    public function test_a_declined_deposit_answers_402_and_lets_the_room_go(): void
    {
        $this->postJson('/reservations', ['guestName' => 'Ali', 'guestEmail' => 'ali@example.com'] + self::MAYA)
            ->assertStatus(402)->assertJsonPath('title', 'DepositDeclined');

        $this->assertSame([['R101', 'compensated', 'c-R101', 'DepositDeclined']], $this->runs());
        $this->assertSame('Cancelled', Reservation::query()->value('status')->value);
        $this->assertSame(0, DB::table('outbox')->count(), 'no confirmation is owed for a booking that was not made');
        $this->postJson('/reservations', self::MAYA)->assertCreated(); // the room is free again
    }

    public function test_a_room_out_of_service_is_refused_at_once(): void
    {
        DB::table('rooms')->where('number', 'R7')->update(['in_service' => false]);

        $this->postJson('/reservations', self::MAYA)->assertStatus(409)->assertJsonPath('title', 'Unavailable');

        $this->assertSame(0, Reservation::query()->count(), 'nothing was written: the front desk said no before the hold');
        $this->assertSame([], $this->card->calls);
    }

    public function test_a_repeat_while_the_booking_is_unfinished_is_told_to_wait(): void
    {
        $this->sagaThatDiesAfterTheCharge();
        $this->postJson('/reservations', self::MAYA, ['Idempotency-Key' => 'k-7f3a'])->assertStatus(500); // charged, then the app dies

        $repeat = $this->postJson('/reservations', self::MAYA, ['Idempotency-Key' => 'k-7f3a']);

        $repeat->assertStatus(409)->assertJsonPath('title', 'BookingInProgress')->assertHeader('Retry-After', '1');
        $this->assertSame('Pending', Reservation::query()->value('status')->value, 'Pending holds the room meanwhile');
    }

    private function sagaThatDiesAfterTheCharge(): void
    {
        $this->app->instance(BookingSaga::class, new BookingSaga(
            fn (Closure $step): mixed => DB::transaction(fn (): mixed => $step(new HotelWork(
                $this->app->make(BookingService::class),
                $this->app->make(IdempotencyStore::class),
                new PostgresSagaLog(),
            ))),
            $this->card,
            static function (string $chargeRequest): void {
                throw new RuntimeException("crash after {$chargeRequest}");
            },
        ));
    }

    /** @return list<array{0: string, 1: string, 2: string, 3: ?string}> */
    private function runs(): array
    {
        return DB::table('saga_runs')->orderBy('reservation_id')->get()
            ->map(fn ($row): array => [$row->reservation_id, $row->state, $row->charge_request, $row->outcome])->all();
    }
}
