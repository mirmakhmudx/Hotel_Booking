<?php

declare(strict_types=1);

namespace App\Hotel\Rooms\Internal;

use App\Hotel\Rooms\FrontDesk;
use App\Hotel\Rooms\Room;

/** P12c: the front desk in an array, for the saga tests. Every room is in service until a test says otherwise. */
final class InMemoryFrontDesk implements FrontDesk
{
    /** @var list<string> room numbers out of service */
    public array $outOfService = [];

    public function inService(Room $room): bool
    {
        return ! in_array((string) $room->number, $this->outOfService, true);
    }
}
