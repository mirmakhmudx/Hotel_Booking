<?php

declare(strict_types=1);

// Sends two POST /reservations for the same room and the same nights at the same moment.
//
//   php tools/race-http.php                          both requests to http://localhost:5080
//   php tools/race-http.php http://localhost:5081    Omar's request to the second instance
//
// Start the app with HOTEL_SLOW_STEP=1 first, otherwise the gap is too small to hit reliably.
// Maya goes first and Omar 500 ms later, so the output is the same on every run.

$mayaBase = 'http://localhost:5080';
$omarBase = $argv[1] ?? $mayaBase;

$maya = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];
$omar = array_merge($maya, ['guestName' => 'Omar', 'guestEmail' => 'omar@example.com']);

function request(string $base, array $body): CurlHandle
{
    $handle = curl_init($base . '/reservations');
    curl_setopt_array($handle, [
        CURLOPT_POST => true,
        CURLOPT_POSTFIELDS => json_encode($body),
        CURLOPT_HTTPHEADER => ['Content-Type: application/json', 'Accept: application/json'],
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_TIMEOUT => 30,
    ]);

    return $handle;
}

function label(int $status): string
{
    return match ($status) {
        201 => '201 Created   ',
        409 => '409 Conflict  ',
        400 => '400 Bad Request  ',
        default => $status . '  ',
    };
}

@file_get_contents($mayaBase . '/stats'); // warm-up: the first request to a fresh server is the slowest

echo "Two bookings for R7, 2026-11-12 to 2026-11-14, sent at the same moment.\n";
if ($omarBase !== $mayaBase) {
    echo "Maya -> {$mayaBase}   Omar -> {$omarBase}\n";
}
echo "\n";

$multi = curl_multi_init();
$mayaHandle = request($mayaBase, $maya);
$omarHandle = request($omarBase, $omar);
curl_multi_add_handle($multi, $mayaHandle);

$started = microtime(true);
$omarAdded = false;
$running = 1;

do {
    curl_multi_exec($multi, $running);

    if (! $omarAdded && microtime(true) - $started >= 0.5) { // Omar clicks a moment after Maya
        curl_multi_add_handle($multi, $omarHandle);
        $omarAdded = true;
        curl_multi_exec($multi, $running);
    }

    if ($running > 0 || ! $omarAdded) {
        curl_multi_select($multi, 0.05);
    }
} while ($running > 0 || ! $omarAdded);

$answers = [];
foreach (['Maya' => $mayaHandle, 'Omar' => $omarHandle] as $name => $handle) {
    $status = (int) curl_getinfo($handle, CURLINFO_RESPONSE_CODE);
    $answers[$name] = $status === 0
        ? 'NO ANSWER (connection failed: ' . curl_error($handle) . ')'
        : label($status) . curl_multi_getcontent($handle);
    echo "{$name} -> {$answers[$name]}\n";
}

$accepted = count(array_filter($answers, static fn (string $a): bool => str_starts_with($a, '201')));
echo "\nConfirmed reservations for R7 on 12-14 Nov: {$accepted}\n";
if ($accepted > 1) {
    echo "DOUBLE BOOKED: the room has two confirmed reservations for the same nights.\n";
} elseif ($accepted === 1) {
    echo "CORRECT: one booking was accepted and one was refused.\n";
} else {
    echo "NOBODY BOOKED: both were refused. Is the table empty? (TRUNCATE reservations first)\n";
}
