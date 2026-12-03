<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Notifications\Internal\NotificationWorker;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Tests\TestCase;

/** P10 over HTTP: a one-second email sender no longer costs the guest a second, and GET /stats shows it. */
final class NotificationQueueApiTest extends TestCase
{
    use DatabaseTruncation;

    public function test_a_booking_answers_at_once_and_the_worker_sends_the_email_later(): void
    {
        config(['hotel.email_seconds' => 1, 'hotel.queue' => 'memory', 'hotel.queue_capacity' => 10, 'hotel.notifications' => 'queue']); // P12c: the outbox is the default
        Room::create(['number' => 'R7', 'type' => 'Standard']);

        $started = microtime(true);
        $this->postJson('/reservations', [
            'guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7',
            'checkIn' => '2026-12-01', 'checkOut' => '2026-12-02',
        ])->assertCreated()->assertJsonPath('notificationFailed', false);
        $this->assertLessThan(0.5, microtime(true) - $started, 'the booking must not wait for the one-second email');

        $this->getJson('/stats')->assertJson([
            'notificationsAccepted' => 1, 'notificationsRejected' => 0,
            'notificationsCompleted' => 0, 'notificationsQueued' => 1,
        ]);

        $this->app->make(NotificationWorker::class)->drainNow(); // the worker: one second for the email

        $this->getJson('/stats')->assertJson([
            'notificationsAccepted' => 1, 'notificationsCompleted' => 1, 'notificationsQueued' => 0,
        ]);
    }
}
