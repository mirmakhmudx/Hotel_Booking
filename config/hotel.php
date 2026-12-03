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

    // P12: the connection (config/database.php) that answers reads which may be a moment old.
    // replica = the streaming replica; pgsql = the primary itself, a replica that is never behind
    // (the tests, and a laptop without bin/replica.sh).
    'replica_connection' => env('HOTEL_REPLICA_CONNECTION', 'replica'),

    // P12 Step 4: how long a guest's own reads stay on the primary after she writes. It must be far
    // longer than the lag measured in docs/replica-lag.md.
    'read_your_writes_seconds' => (int) env('HOTEL_READ_YOUR_WRITES_SECONDS', 5),

    // P12c: the card company that takes the deposit. postgres = its database (connection `payments`);
    // memory = the four guests' cards in an array; simulated = always charged (the tests written before P12c).
    'payments' => env('HOTEL_PAYMENTS', 'postgres'),

    // P12c: outbox = the confirmation is a row in the booking's own transaction, delivered by
    // `php artisan hotel:outbox`; queue = P10's bounded queue (Step 1 shows what it loses).
    'notifications' => env('HOTEL_NOTIFICATIONS', 'outbox'),

    // P12c crash switches. artisan serve passes shell variables to its server only with --no-reload.
    // Step 4: stop the app after the card company took the money and before saga_runs says so.
    'crash_after_charge' => (bool) env('HOTEL_CRASH_AFTER_CHARGE', false),
    // Step 2: stop `hotel:outbox` after a note is published and before it is marked sent.
    'crash_before_mark' => (bool) env('HOTEL_CRASH_BEFORE_MARK', false),
];
