<?php

declare(strict_types=1);

namespace App\Console\Commands;

use Illuminate\Console\Command;
use Illuminate\Contracts\Http\Kernel;
use Illuminate\Http\Request;

/**
 * Used by the P11 test: ONE real POST /reservations, through the whole HTTP stack, in ONE process with its
 * own database connection. It boots, prints READY, waits for "go" on stdin, then sends the request with the
 * given Idempotency-Key and prints "RESULT <status> <body>". Not meant for people.
 */
final class HotelPostBooking extends Command
{
    protected $signature = 'hotel:post-booking {key} {guest} {email} {room} {checkIn} {checkOut}';

    protected $description = 'P11 helper: one keyed booking request in its own process (waits for "go" on stdin)';

    protected $hidden = true;

    public function handle(Kernel $kernel): int
    {
        $body = json_encode([
            'guestName' => $this->argument('guest'),
            'guestEmail' => $this->argument('email'),
            'room' => $this->argument('room'),
            'checkIn' => $this->argument('checkIn'),
            'checkOut' => $this->argument('checkOut'),
        ], JSON_THROW_ON_ERROR);

        $request = Request::create('/reservations', 'POST', server: [
            'CONTENT_TYPE' => 'application/json',
            'HTTP_ACCEPT' => 'application/json',
            'HTTP_IDEMPOTENCY_KEY' => (string) $this->argument('key'),
        ], content: $body);

        $this->line('READY');
        fflush(STDOUT);
        fgets(STDIN); // wait for the starting gun

        $response = $kernel->handle($request);
        $this->line('RESULT ' . $response->getStatusCode() . ' ' . $response->getContent());

        return self::SUCCESS;
    }
}
