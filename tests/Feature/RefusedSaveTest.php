<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

/**
 * P09 / ADR-003: when the database refuses the save, every strategy answers Unavailable, never a 500.
 * To reach the constraint, the "slow step" itself slips a clashing booking in between the check and
 * the save, so the pre-check said "free" and only PostgreSQL can stop the second row.
 */
final class RefusedSaveTest extends TestCase
{
    use DatabaseTruncation;

    public function test_unprotected_maps_the_refusal_to_unavailable(): void
    {
        $this->assertRefusalBecomesUnavailable(ConcurrencyStrategy::Unprotected);
    }

    public function test_optimistic_maps_the_refusal_to_unavailable(): void
    {
        $this->assertRefusalBecomesUnavailable(ConcurrencyStrategy::Optimistic);
    }

    public function test_row_lock_maps_the_refusal_to_unavailable(): void
    {
        $this->assertRefusalBecomesUnavailable(ConcurrencyStrategy::RowLock);
    }

    public function test_a_busy_room_answers_503_with_retry_after(): void
    {
        Room::create(['number' => 'R7', 'type' => 'Standard']);
        $busy = new class extends \RuntimeException implements Pause {
            public function wait(): void
            {
                throw new TooMuchContention('busy');
            }
        };
        $this->app->instance(Pause::class, $busy);
        $this->app->instance(ConcurrencyStrategy::class, ConcurrencyStrategy::RowLock);

        $this->postJson('/reservations', [
            'guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7',
            'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14',
        ])
            ->assertStatus(503)
            ->assertHeader('Retry-After', '1')
            ->assertExactJson([
                'title' => 'Busy',
                'status' => 503,
                'detail' => 'Too many bookings for this room at the same moment. Nothing was saved; try again.',
            ]);

        $this->assertSame(0, Reservation::query()->count());
    }

    private function assertRefusalBecomesUnavailable(ConcurrencyStrategy $strategy): void
    {
        $room = Room::create(['number' => 'R7', 'type' => 'Standard']);
        $maya = Guest::create(['name' => 'Maya', 'email' => 'maya@example.com']);
        $omar = Guest::create(['name' => 'Omar', 'email' => 'omar@example.com']);
        $stay = new DateRange('2026-11-12', '2026-11-14');

        // Maya's booking arrives during Omar's slow step: after his check, before his save.
        $mayaSlipsIn = new class ($maya, $room, $stay) implements Pause {
            public function __construct(private Guest $guest, private Room $room, private DateRange $stay)
            {
            }

            public function wait(): void
            {
                DB::table('reservations')->insert([
                    'guest_id' => $this->guest->getKey(),
                    'room_id' => $this->room->getKey(),
                    'check_in' => $this->stay->checkIn->toDateString(),
                    'check_out' => $this->stay->checkOut->toDateString(),
                    'status' => 'Confirmed',
                    'created_at' => now(),
                    'updated_at' => now(),
                ]);
            }
        };

        $service = $this->app->makeWith(BookingService::class, [
            'notifications' => new EmailNotificationSender(),
            'pause' => $mayaSlipsIn,
            'strategy' => $strategy,
        ]);

        $result = $service->reserve($omar, $room, $stay);

        $this->assertSame('Unavailable', (string) $result, $strategy->value . ' must answer Unavailable, not throw');
        $this->assertLessThanOrEqual(1, $this->app->make(ReservationStore::class)->countConfirmed($room, $stay));
        $this->assertSame(0, Reservation::query()->where('guest_id', $omar->getKey())->count(), 'Omar must not be saved');
    }
}
