<?php

declare(strict_types=1);

namespace App\Hotel\Notifications;

/**
 * P10 · A sender that publishes its four counters. The Api takes this contract rather than the
 * concrete queued sender, so it never imports Notifications' internal code and the module border
 * still holds.
 */
interface CountingNotificationSender extends NotificationSender
{
    public function counts(): NotificationCounts;
}
