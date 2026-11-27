<?php

declare(strict_types=1);

namespace App\Hotel\Notifications\Internal;

use App\Hotel\Notifications\Confirmation;
use App\Hotel\Notifications\NotificationSender;

/**
 * Simulated: counts the emails it would send and needs no network.
 *
 * P10 · sendSeconds makes it as slow as a real mail server (HOTEL_EMAIL_SECONDS). At one second, a
 * booking that does a few milliseconds of work becomes a one-second request, as long as the email
 * is sent inside the request.
 */
final class EmailNotificationSender implements NotificationSender
{
    private int $sent = 0;

    public function __construct(private readonly float $sendSeconds = 0)
    {
    }

    public function sendConfirmation(Confirmation $confirmation): void
    {
        if ($this->sendSeconds > 0) {
            usleep((int) round($this->sendSeconds * 1_000_000));
        }

        $this->sent++;
    }

    public function sent(): int
    {
        return $this->sent;
    }
}
