<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Internal\EloquentReservationStore;
use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Database\QueryException;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Tests\TestCase;

/**
 * The pre-check (hasOverlap) is a convenience; the promise is the rule.
 * Nothing here calls hasOverlap(): save() itself must be refused by PostgreSQL.
 */
final class DatabaseRefusesOverlapTest extends TestCase
{
    use DatabaseTruncation;

    public function test_the_store_refuses_an_overlapping_save_even_without_the_pre_check(): void
    {
        [$store, $guest, $room] = $this->hotel();
        $stay = new DateRange('2026-11-12', '2026-11-14');

        $store->save(Reservation::place($guest, $room, $stay));

        try {
            $store->save(Reservation::place($guest, $room, new DateRange('2026-11-13', '2026-11-15')));
            $this->fail('The second, overlapping save should have been refused by the database.');
        } catch (QueryException $failure) {
            $this->assertSame(NoDoubleBookingConstraint::SQLSTATE, (string) $failure->getCode());
            $this->assertStringContainsString(NoDoubleBookingConstraint::NAME, $failure->getMessage());
        }

        $this->assertSame(1, $store->countConfirmed($room, $stay));
    }

    public function test_the_check_out_day_is_free_for_the_next_guest(): void
    {
        [$store, $guest, $room] = $this->hotel();

        $store->save(Reservation::place($guest, $room, new DateRange('2026-11-12', '2026-11-14')));
        $store->save(Reservation::place($guest, $room, new DateRange('2026-11-14', '2026-11-16'))); // no shared night

        $this->assertSame(2, Reservation::query()->count());
    }

    public function test_a_cancelled_booking_does_not_block_the_room(): void
    {
        [$store, $guest, $room] = $this->hotel();
        $stay = new DateRange('2026-11-12', '2026-11-14');

        $first = Reservation::place($guest, $room, $stay);
        $store->save($first);
        $first->cancel();
        $store->save($first);

        $store->save(Reservation::place($guest, $room, $stay)); // the same nights again: allowed

        $this->assertSame(1, $store->countConfirmed($room, $stay));
    }

    /** @return array{0: EloquentReservationStore, 1: Guest, 2: Room} */
    private function hotel(): array
    {
        $this->assertTrue(
            NoDoubleBookingConstraint::exists(),
            'The constraint is missing in the test database: run php artisan migrate --env=testing',
        );

        $room = Room::query()->firstOrCreate(['number' => 'R7'], ['type' => 'Standard']);
        $guest = Guest::query()->firstOrCreate(['email' => 'maya@example.com'], ['name' => 'Maya']);

        return [app(EloquentReservationStore::class), $guest, $room];
    }
}
