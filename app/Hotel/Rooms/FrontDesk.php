<?php

declare(strict_types=1);

namespace App\Hotel\Rooms;

/**
 * P12c: the front desk knows which rooms are out of service today - a burst pipe, a broken lock.
 * It is asked live, every time: a room can go out of service while a booking of it is being made.
 */
interface FrontDesk
{
    public function inService(Room $room): bool;
}
