<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use App\Hotel\Reservations\Reservation;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\Artisan;
use Tests\TestCase;

/**
 * P09: the demos run on the list store; they never touch the reservations table or the constraint.
 * Artisan::call, not $this->artisan(): the race demo uses Fibers, and $this->artisan() runs the
 * command from a destructor, where PHP does not allow switching Fibers.
 */
final class HotelDemoCommandTest extends TestCase
{
    use DatabaseTruncation;

    public function test_race_demo_keeps_one_guest_and_leaves_the_database_alone(): void
    {
        $this->assertSame(0, Artisan::call('hotel:demo', ['--race' => true]));
        $output = Artisan::output();

        $this->assertStringContainsString('Maya: Accepted R101', $output);
        $this->assertStringContainsString('Omar: Unavailable', $output);
        $this->assertStringContainsString('Only one guest has R7.', $output);
        $this->assertTrue(NoDoubleBookingConstraint::exists());
        $this->assertSame(0, Reservation::query()->count());
    }

    public function test_unprotected_race_demo_still_shows_the_version_1_bug_in_memory(): void
    {
        $this->assertSame(0, Artisan::call('hotel:demo', ['--race' => true, '--unprotected' => true]));

        $this->assertStringContainsString('Double booking! Both requests checked before either one saved.', Artisan::output());
        $this->assertTrue(NoDoubleBookingConstraint::exists());
        $this->assertSame(0, Reservation::query()->count());
    }
}
