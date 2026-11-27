<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Notifications\NotificationCounts;
use LogicException;

/** With HOTEL_QUEUE=none there is no queue: GET /stats shows four zeros instead of four counters. */
final class NoQueueCounts implements CountingNotificationSender
{
    public function sendConfirmation(Confirmation $confirmation): void
    {
        throw new LogicException('NoQueueCounts only answers counts(); the real sender is bound as NotificationSender.');
    }

    public function counts(): NotificationCounts
    {
        return new NotificationCounts(0, 0, 0, 0);
    }
}
