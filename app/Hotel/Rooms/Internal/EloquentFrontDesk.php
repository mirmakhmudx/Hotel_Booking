<?php

declare(strict_types=1);

namespace App\Hotel\Rooms\Internal;

use App\Hotel\Rooms\FrontDesk;
use App\Hotel\Rooms\Room;
use Illuminate\Support\Facades\DB;

/** P12c: reads rooms.in_service on the default connection, so the answer is part of the caller's transaction. */
final class EloquentFrontDesk implements FrontDesk
{
    public function inService(Room $room): bool
    {
        return (bool) DB::scalar('SELECT in_service FROM rooms WHERE id = ?', [$room->getKey()]);
    }
}
