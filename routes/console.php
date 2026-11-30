<?php

use Illuminate\Foundation\Inspiring;
use Illuminate\Support\Facades\Artisan;
use Illuminate\Support\Facades\Schedule;

Artisan::command('inspire', function () {
    $this->comment(Inspiring::quote());
})->purpose('Display an inspiring quote');

// P11: idempotency keys live 24 hours (docs/adr-005-idempotent-booking.md). Runs with `php artisan schedule:work`
// (or the system cron that calls `php artisan schedule:run` every minute).
Schedule::command('hotel:forget-keys')->daily();
