<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Hotel\Reservations\Comparison;
use App\Hotel\Reservations\Versions;
use PHPUnit\Framework\TestCase;

/** P12c Step 5: one counter per machine, compared counter by counter. */
final class VersionsTest extends TestCase
{
    public function test_an_edit_that_saw_exactly_what_is_stored_is_the_same(): void
    {
        $this->assertSame(Comparison::Same, Versions::compare(['A' => 2, 'B' => 1], ['A' => 2, 'B' => 1]));
    }

    public function test_an_edit_that_missed_a_stored_change_is_older(): void
    {
        $this->assertSame(Comparison::Older, Versions::compare(['A' => 1, 'B' => 1], ['A' => 2, 'B' => 1]));
    }

    public function test_an_edit_that_saw_everything_and_more_is_newer_and_moves_this_machine_on(): void
    {
        $this->assertSame(Comparison::Newer, Versions::compare(['A' => 1, 'B' => 1], ['A' => 1]));
        $this->assertSame(['A' => 2, 'B' => 1], Versions::advance(['A' => 1, 'B' => 1], ['A' => 1]));
    }

    public function test_two_edits_that_never_saw_each_other_clash(): void
    {
        // The tablet's {"B": 1} has no A at all: a machine missing from one side counts as 0 there.
        $this->assertSame(Comparison::Clash, Versions::compare(['B' => 1], ['A' => 1]));
    }
}
