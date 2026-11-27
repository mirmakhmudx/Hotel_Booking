<?php

declare(strict_types=1);

// P10 · Sends a burst of bookings as fast as it can, one after another, then reads GET /stats.
//
//   php tools/burst.php                          30 bookings to http://localhost:5080
//   php tools/burst.php http://localhost:5081 30
//
// Every booking is for a different room and night - R7 and R8, one night each, 1 to 15 December - so
// all 30 are legal under P09's exclusion constraint and nothing is refused by the booking rule.
// Whatever is refused here was refused by the notification queue, which is the thing being measured.
// Start from an empty December (php artisan migrate:fresh --seed), and start the app with
// HOTEL_EMAIL_SECONDS=1 so the confirmation sender is as slow as a real mail server.

$base = rtrim($argv[1] ?? 'http://localhost:5080', '/');
$burst = max(1, (int) ($argv[2] ?? 30));

function call(string $method, string $url, ?array $body = null): array
{
    $handle = curl_init($url);
    curl_setopt_array($handle, [
        CURLOPT_CUSTOMREQUEST => $method,
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_TIMEOUT => 60,
        CURLOPT_HTTPHEADER => ['Content-Type: application/json', 'Accept: application/json'],
    ] + ($body === null ? [] : [CURLOPT_POSTFIELDS => json_encode($body)]));
    $answer = curl_exec($handle);
    $status = (int) curl_getinfo($handle, CURLINFO_RESPONSE_CODE);
    curl_close($handle);

    return [$status, is_string($answer) ? $answer : ''];
}

[$status] = call('GET', $base . '/stats'); // warm-up: the first request to a fresh server is the slowest
if ($status !== 200) {
    fwrite(STDERR, "The app does not answer at {$base} (status {$status}). Start it: php artisan serve --port=5080\n");
    exit(2);
}

echo "Sending {$burst} bookings, one after another...\n\n";

$accepted = 0;
$rejected = 0;
$slowest = 0.0;
$started = microtime(true);

for ($index = 0; $index < $burst; $index++) {
    $night = 1 + intdiv($index, 2) % 15;
    $room = $index % 2 === 0 ? 'R7' : 'R8';
    $body = [
        'guestName' => "Guest{$night}{$room}",
        'guestEmail' => "guest{$night}{$room}@example.com",
        'room' => $room,
        'checkIn' => sprintf('2026-12-%02d', $night),
        'checkOut' => sprintf('2026-12-%02d', $night + 1),
    ];

    $one = microtime(true);
    [$status] = call('POST', $base . '/reservations', $body);
    $slowest = max($slowest, microtime(true) - $one);
    $status === 201 ? $accepted++ : $rejected++;
}

$total = microtime(true) - $started;

echo "Accepted: {$accepted}\n";
echo "Rejected: {$rejected}\n";
echo $slowest >= 1 ? sprintf("Slowest booking: %.2f s\n", $slowest) : sprintf("Slowest booking: %d ms\n", (int) round($slowest * 1000));
echo sprintf("Total: %.1f s\n\n", $total);
echo "GET /stats\n";
echo call('GET', $base . '/stats')[1] . "\n";
