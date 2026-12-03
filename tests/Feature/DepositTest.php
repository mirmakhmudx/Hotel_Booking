<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Payments\Internal\InMemoryPaymentService;
use App\Hotel\Payments\PaymentService;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Tests\TestCase;

/** P12b: a booking takes 120 EUR a night from the guest's account, or is not made. */
final class DepositTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    private InMemoryPaymentService $payments;

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
        $this->payments = new InMemoryPaymentService();
        $this->app->instance(PaymentService::class, $this->payments);
    }

    public function test_a_booking_takes_the_deposit(): void
    {
        $booked = $this->postJson('/reservations', self::MAYA); // R7, 12-14 November: two nights

        $booked->assertCreated()->assertJsonPath('id', 'R101');
        $this->assertSame(['R101' => 24000], $this->payments->taken);
        $this->assertSame(26000, $this->payments->balances['maya@example.com'], '500 - 240');
    }

    public function test_a_declined_deposit_books_nothing(): void
    {
        // Ali has 100 EUR in his account; two nights cost 240.
        $refused = $this->postJson('/reservations', ['guestName' => 'Ali', 'guestEmail' => 'ali@example.com'] + self::MAYA);

        $refused->assertStatus(402)->assertExactJson([
            'title' => 'DepositDeclined', 'status' => 402, 'detail' => 'The deposit for this stay could not be taken.',
        ]);
        $this->assertSame(0, Reservation::query()->count(), 'no booking was saved');
        $this->assertSame(10000, $this->payments->balances['ali@example.com'], 'and no money was taken');
    }
}
