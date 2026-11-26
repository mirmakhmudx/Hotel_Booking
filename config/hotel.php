<?php

return [
    // P08: HOTEL_CACHE=false switches the search cache off, to measure the search without it (Step 1).
    'cache' => (bool) env('HOTEL_CACHE', true),

    // P09: unprotected | atomic | optimistic | lock. The default is the short row-lock transaction.
    'concurrency' => env('HOTEL_CONCURRENCY', 'lock'),

    // P09 Step 1: seconds every booking waits between the check and the save (0 = normal).
    // Only for your own laptop: it makes the race happen on every run.
    'slow_step' => (float) env('HOTEL_SLOW_STEP', 0),
];
