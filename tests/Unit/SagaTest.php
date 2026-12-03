<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Api\Saga\BookingSaga;
use App\Api\Saga\HotelWork;
use App\Api\Saga\InMemorySagaLog;
use App\Api\Saga\SagaOutcome;
use App\Hotel\Payments\Internal\InMemoryCardCompany;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Internal\InMemoryIdempotencyStore;
use App\Hotel\Reservations\Internal\InMemoryReservationStore;
use App\Hotel\Rooms\Internal\InMemoryFrontDesk;
use App\Hotel\Rooms\Internal\InMemoryRoomCatalog;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\NullPause;
use Closure;
use RuntimeException;
use Tests\Support\FakeNotificationSender;
use Tests\TestCase;

/** P12c Step 3 and 4: hold, charge, confirm - and amends, not rollback, for a later step that is refused. */
final class SagaTest extends TestCase
{
    private InMemoryReservationStore $store;

    private InMemoryIdempotencyStore $keys;

    private InMemorySagaLog $runs;

    private InMemoryFrontDesk $desk;

    private InMemoryCardCompany $card;

    private FakeNotificationSender $sender;

    private Room $r8;

    protected function setUp(): void
    {
        parent::setUp();

        $this->store = new InMemoryReservationStore();
        $this->keys = new InMemoryIdempotencyStore();
        $this->runs = new InMemorySagaLog();
        $this->desk = new InMemoryFrontDesk();
        $this->card = new InMemoryCardCompany();
        $this->sender = new FakeNotificationSender();
        $this->r8 = (new Room(['number' => 'R8', 'type' => 'Deluxe']))->forceFill(['id' => 8]);
    }

    public function test_a_booking_that_goes_well_ends_done_with_one_charge(): void
    {
        $answer = $this->saga()->book($this->guest('Nora'), $this->r8, $this->stay());

        $this->assertSame(SagaOutcome::Booked, $answer->outcome);
        $this->assertSame('done', $this->state());
        $this->assertSame('Confirmed', $this->store->find('R101')->status->value);
        $this->assertSame(['c-R101' => ['charge', 24000]], $this->card->charges);
        $this->assertCount(1, $this->sender->sent, 'the confirmation, written with the Confirmed');
    }

    public function test_a_declined_deposit_lets_the_room_go_and_frees_the_key(): void
    {
        $answer = $this->saga()->book($this->guest('Ali'), $this->r8, $this->stay(), 'k-ali', 'ali');

        $this->assertSame(SagaOutcome::DepositDeclined, $answer->outcome);
        $this->assertSame('compensated', $this->state());
        $this->assertSame('Cancelled', $this->store->find('R101')->status->value);
        $this->assertTrue($this->keys->claim('k-ali', 'ali')->claimed, 'a later attempt with the key books afresh');
    }

    public function test_a_room_that_goes_out_of_service_is_refunded_and_let_go(): void
    {
        // Between the charge and the confirm, the front desk takes R8 out of service.
        $answer = $this->saga(fn () => $this->desk->outOfService[] = 'R8')->book($this->guest('Nora'), $this->r8, $this->stay());

        $this->assertSame(SagaOutcome::RoomWithdrawn, $answer->outcome);
        $this->assertSame('compensated', $this->state());
        $this->assertSame('Cancelled', $this->store->find('R101')->status->value);
        $this->assertSame(['charge c-R101', 'refund r-R101'], $this->card->calls);
        $this->assertSame(50000, $this->card->balances['nora@example.com'], 'charged, then given back');
    }

    public function test_a_refund_the_card_refuses_leaves_the_run_stuck_for_a_person(): void
    {
        $answer = $this->saga(function (): void {
            $this->desk->outOfService[] = 'R8';
            $this->card->closed[] = 'nora@example.com';
        })->book($this->guest('Nora'), $this->r8, $this->stay());

        $this->assertSame(SagaOutcome::RoomWithdrawn, $answer->outcome, 'the guest is told what was decided');
        $this->assertSame('stuck', $this->state());
        $this->assertSame('refund r-R101 refused: the card is closed', $this->runs->find('R101')->note);
        $this->assertSame('Cancelled', $this->store->find('R101')->status->value, 'the room does not wait for the money');
        $this->assertSame(26000, $this->card->balances['nora@example.com'], 'the 240 is still owed');
    }

    public function test_a_run_resumed_after_a_crash_charges_the_card_once(): void
    {
        try {
            $this->saga(static function (): void {
                throw new RuntimeException('crash'); // charged, then the app dies
            })->book($this->guest('Nora'), $this->r8, $this->stay());
            $this->fail('the crash did not happen');
        } catch (RuntimeException) {
        }
        $this->assertSame('room_reserved', $this->state(), 'the run never heard about the charge');

        $resumed = $this->saga()->resumeUnfinished(); // the restarted app

        $this->assertSame([['R101', 'room_reserved', 'done']], $resumed);
        $this->assertSame(['charge c-R101', 'charge c-R101'], $this->card->calls, 'the same request id, sent again');
        $this->assertSame(['c-R101' => ['charge', 24000]], $this->card->charges, 'and taken once');
    }

    private function saga(?Closure $afterCharge = null): BookingSaga
    {
        $service = new BookingService(new InMemoryRoomCatalog([$this->r8]), $this->store, $this->sender, new NullPause(), frontDesk: $this->desk);
        $work = new HotelWork($service, $this->keys, $this->runs);

        return new BookingSaga(static fn (Closure $step): mixed => $step($work), $this->card,
            $afterCharge === null ? null : static function (string $request) use ($afterCharge): void {
                $afterCharge();
            });
    }

    private function guest(string $name): Guest
    {
        return (new Guest(['name' => $name, 'email' => strtolower($name) . '@example.com']))->forceFill(['id' => crc32($name)]);
    }

    private function stay(): DateRange
    {
        return new DateRange('2026-11-20', '2026-11-22');
    }

    private function state(string $reservationId = 'R101'): string
    {
        return $this->runs->find($reservationId)->state;
    }
}
