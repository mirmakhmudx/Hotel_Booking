<?php

return [
    // P08: HOTEL_CACHE=false switches the search cache off, to measure the search without it (Step 1).
    'cache' => (bool) env('HOTEL_CACHE', true),

    // P09: unprotected | atomic | optimistic | lock. The default is the short row-lock transaction.
    'concurrency' => env('HOTEL_CONCURRENCY', 'lock'),

    // P09 Step 1: seconds every booking waits between the check and the save (0 = normal).
    // Only for your own laptop: it makes the race happen on every run.
    'slow_step' => (float) env('HOTEL_SLOW_STEP', 0),

    // P10 Step 1: seconds the simulated email sender takes, like a real mail server (0 = instant).
    'email_seconds' => (float) env('HOTEL_EMAIL_SECONDS', 0),

    // P10: where confirmations go. redis = a bounded queue in Redis, sent by `php artisan hotel:notifications`;
    // none = sent inside the request (the P09 behaviour, the "before" of docs/queue-trace.md);
    // memory = a PHP array, only useful inside one process (the tests).
    'queue' => env('HOTEL_QUEUE', 'redis'),

    // P10 Step 4: how many confirmations may wait. A confirmation that does not fit is refused and counted.
    'queue_capacity' => (int) env('HOTEL_QUEUE_CAPACITY', 10),
];
