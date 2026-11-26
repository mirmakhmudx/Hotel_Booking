#!/usr/bin/env bash
# Fix 2: hotel:demo --race prints "Only one guest has R7." and no app command lifts the
# database constraint any more.
#
#  - app/Console/Commands/HotelDemo.php   rewritten: demo and --race run on the list store (in memory);
#                                          they never delete reservations and never drop the constraint.
#                                          --race --unprotected still shows the version 1 bug, in memory.
#  - app/Console/Commands/HotelRace.php   --without-constraint removed; asks before deleting reservations
#                                          (--force skips the question); refuses if the constraint is missing.
#  - tests/Feature/HotelDemoCommandTest.php  NEW: 2 tests
#  - docs and one error message updated
#
# Usage, from the project folder (the one that contains 'artisan'):
#   bash fix-2-race-demo.sh
# Undo everything: git checkout -- app docs && rm tests/Feature/HotelDemoCommandTest.php
# Works on macOS and Linux (uses perl, not sed -i).

set -euo pipefail

if [ ! -f artisan ] || [ ! -f app/Console/Commands/HotelDemo.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi

if ! git diff --quiet -- app/Console/Commands/HotelDemo.php app/Console/Commands/HotelRace.php 2>/dev/null; then
  echo "HotelDemo.php or HotelRace.php has uncommitted changes. Commit or stash them first."
  exit 1
fi

cat > app/Console/Commands/HotelDemo.php <<'PHP_EOF'
<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Internal\InMemoryReservationStore;
use App\Hotel\Rooms\Internal\InMemoryRoomCatalog;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\FiberPause;
use App\Hotel\Support\FiberScheduler;
use App\Hotel\Support\NullPause;
use App\Hotel\Support\Pause;
use Illuminate\Console\Command;
use Illuminate\Support\Collection;

/**
 * The P03 demo and the --race demo, on the LIST store (in memory), as in the activity sheets.
 * It never touches PostgreSQL: it does not delete reservations and it never lifts the
 * database constraint. The real race against the database is hotel:race and tools/race-http.php.
 */
final class HotelDemo extends Command
{
    protected $signature = 'hotel:demo
        {--race : Two guests book the same room at the same moment}
        {--unprotected : With --race: show the version 1 bug (check, gap, save) instead of the repair}';

    protected $description = 'P03 demo: the requirement examples, or --race: two guests book the same room at once (in memory, the database is not touched)';

    private InMemoryReservationStore $store;

    private Room $r7;

    private Room $r8;

    public function handle(): int
    {
        $this->store = new InMemoryReservationStore();
        $this->r7 = (new Room(['number' => 'R7', 'type' => 'Standard']))->forceFill(['id' => 1]);
        $this->r8 = (new Room(['number' => 'R8', 'type' => 'Deluxe']))->forceFill(['id' => 2]);

        return $this->option('race') ? $this->runRace() : $this->runDemo();
    }

    private function runDemo(): int
    {
        $email = new EmailNotificationSender();
        $service = $this->service($email, new NullPause(), ConcurrencyStrategy::RowLock);
        $maya = $this->guest(1, 'Maya');
        $omar = $this->guest(2, 'Omar');
        $nora = $this->guest(3, 'Nora');

        $this->line('Free rooms 12-14 Nov: ' . $this->names($service->findFreeRooms($this->nov(12, 14))));
        $this->line('Maya books R7 12-14 Nov: ' . $service->reserve($maya, $this->r7, $this->nov(12, 14)));
        $this->line('Omar books R7 13-15 Nov: ' . $service->reserve($omar, $this->r7, $this->nov(13, 15)));
        $this->line('Nora books R7 14-16 Nov: ' . $service->reserve($nora, $this->r7, $this->nov(14, 16)));
        $this->line('Omar books R8 15-15 Nov: ' . $service->reserve($omar, $this->r8, $this->nov(15, 15)));
        $this->line('Free rooms 12-14 Nov: ' . $this->names($service->findFreeRooms($this->nov(12, 14))));
        $this->line('Maya cancels R101: ' . $this->boolText($service->cancel('R101')));
        $this->line('Free rooms 12-14 Nov: ' . $this->names($service->findFreeRooms($this->nov(12, 14))));
        $this->line('Confirmation emails sent: ' . $email->sent());

        return self::SUCCESS;
    }

    private function runRace(): int
    {
        // P09: the configured strategy (HOTEL_CONCURRENCY, default lock). The list store checks and saves
        // with no gap in between, which is its in-process lock. --unprotected brings the gap back.
        $strategy = $this->option('unprotected')
            ? ConcurrencyStrategy::Unprotected
            : ConcurrencyStrategy::from((string) config('hotel.concurrency', 'lock'));

        // Each request spends half a second between checking and saving (only the unprotected one pauses).
        $service = $this->service(new EmailNotificationSender(), new FiberPause(500), $strategy);
        $maya = $this->guest(1, 'Maya');
        $omar = $this->guest(2, 'Omar');
        $stay = $this->nov(12, 14);
        $results = [];

        $this->line('Maya and Omar both book R7 for 12-14 Nov at the same moment...');

        $scheduler = new FiberScheduler();
        $scheduler->spawn(0, function () use (&$results, $service, $maya, $stay): void {
            $results['Maya'] = $service->reserve($maya, $this->r7, $stay);
        });
        $scheduler->spawn(100, function () use (&$results, $service, $omar, $stay): void { // Omar clicks a moment after Maya
            $results['Omar'] = $service->reserve($omar, $this->r7, $stay);
        });
        $scheduler->run();

        $this->line("Maya: {$results['Maya']}");
        $this->line("Omar: {$results['Omar']}");

        $confirmed = $this->store->countConfirmed($this->r7, $stay);
        $this->line("Confirmed reservations for R7 on 12-14 Nov: {$confirmed}");
        $this->line($confirmed > 1
            ? 'Double booking! Both requests checked before either one saved.'
            : 'Only one guest has R7.');

        return self::SUCCESS;
    }

    private function service(EmailNotificationSender $email, Pause $pause, ConcurrencyStrategy $strategy): BookingService
    {
        return new BookingService(
            new InMemoryRoomCatalog([$this->r7, $this->r8]),
            $this->store,
            $email,
            $pause,
            $strategy,
        );
    }

    private function nov(int $checkIn, int $checkOut): DateRange
    {
        return new DateRange(sprintf('2026-11-%02d', $checkIn), sprintf('2026-11-%02d', $checkOut));
    }

    private function guest(int $id, string $name): Guest
    {
        return (new Guest(['name' => $name, 'email' => strtolower($name) . '@example.com']))->forceFill(['id' => $id]);
    }

    /** @param Collection<int, Room> $rooms */
    private function names(Collection $rooms): string
    {
        return $rooms->pluck('number')->implode(', ');
    }

    private function boolText(bool $value): string
    {
        return $value ? 'True' : 'False';
    }
}
PHP_EOF
echo "Wrote app/Console/Commands/HotelDemo.php"

cat > app/Console/Commands/HotelRace.php <<'PHP_EOF'
<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Console\RaceRunner;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use Illuminate\Console\Command;

/**
 * P09: the real race, two PHP processes per pair, against the database.
 * The database constraint always stays ON: this command never drops it (ADR-003).
 * The runs "without the constraint" were a P09 experiment; their results are in
 * docs/interleaving.md and docs/p09-protect-the-last-seat.md.
 */
final class HotelRace extends Command
{
    protected $signature = 'hotel:race
        {--strategy=lock : unprotected | atomic | optimistic | lock | all}
        {--pairs=100 : how many pairs of guests (S2 asks for 100)}
        {--pause=200 : milliseconds between the check and the save}
        {--force : do not ask before deleting all reservations}';

    protected $description = 'P09: pairs of guests (two real processes each) book the same room at the same moment (DELETES all reservations)';

    public function handle(RaceRunner $runner): int
    {
        // Two races at once share one table and one constraint and spoil each other: allow only one.
        $lock = fopen(storage_path('framework/hotel-race.lock'), 'c'); // released when this process ends

        if ($lock === false || ! flock($lock, LOCK_EX | LOCK_NB)) {
            $this->error('Another hotel:race is already running. Wait for it to finish before starting a new one.');

            return self::FAILURE;
        }

        if (! $this->option('force')
            && ! $this->confirm('hotel:race deletes ALL reservations in database "' . config('database.connections.' . config('database.default') . '.database') . '". Continue?')) {
            $this->line('Nothing was changed.');

            return self::FAILURE;
        }

        if (! NoDoubleBookingConstraint::exists()) {
            $this->error('The database constraint ' . NoDoubleBookingConstraint::NAME . ' is missing. Run: php artisan migrate');

            return self::FAILURE;
        }

        $names = $this->option('strategy') === 'all'
            ? array_map(static fn (ConcurrencyStrategy $s): string => $s->value, ConcurrencyStrategy::cases())
            : [(string) $this->option('strategy')];

        $failed = false;
        $this->line('Database constraint: ON');

        foreach ($names as $name) {
            $failed = $this->runOne(ConcurrencyStrategy::from($name), $runner) || $failed;
        }

        return $failed ? self::FAILURE : self::SUCCESS;
    }

    private function runOne(ConcurrencyStrategy $strategy, RaceRunner $runner): bool
    {
        $pairs = max(1, (int) $this->option('pairs'));
        $results = $runner->run($strategy, $pairs, max(0, (int) $this->option('pause')));

        $double = count(array_filter($results, static fn (array $r): bool => $r['confirmed'] > 1));
        $oneWinner = count(array_filter($results, static fn (array $r): bool => $r['confirmed'] === 1 && $r['accepted'] === 1));
        $refused = count(array_filter($results, static fn (array $r): bool => array_intersect(['RefusedByDatabase', 'DeadlockVictim'], $r['answers']) !== []));
        $other = $pairs - $double - $oneWinner;

        $this->line(sprintf(
            '%-12s pairs=%d  exactly-one-booked=%d  DOUBLE BOOKINGS=%d  other=%d  (second guest stopped by the database: %d)',
            $strategy->value, $pairs, $oneWinner, $double, $other, $refused,
        ));

        foreach ($results as $r) {
            if ($r['confirmed'] !== 1 || $r['accepted'] !== 1) {
                $this->line(sprintf('  pair %d: confirmed=%d answers=[%s]', $r['pair'], $r['confirmed'], implode(' | ', $r['answers'])));
            }
        }

        return $double > 0;
    }
}
PHP_EOF
echo "Wrote app/Console/Commands/HotelRace.php"

cat > tests/Feature/HotelDemoCommandTest.php <<'PHP_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use App\Hotel\Reservations\Reservation;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\Artisan;
use Tests\TestCase;

/**
 * P09: the demos run on the list store; they never touch the reservations table or the constraint.
 * Artisan::call, not $this->artisan(): the race demo uses Fibers, and $this->artisan() runs the
 * command from a destructor, where PHP does not allow switching Fibers.
 */
final class HotelDemoCommandTest extends TestCase
{
    use DatabaseTruncation;

    public function test_race_demo_keeps_one_guest_and_leaves_the_database_alone(): void
    {
        $this->assertSame(0, Artisan::call('hotel:demo', ['--race' => true]));
        $output = Artisan::output();

        $this->assertStringContainsString('Maya: Accepted R101', $output);
        $this->assertStringContainsString('Omar: Unavailable', $output);
        $this->assertStringContainsString('Only one guest has R7.', $output);
        $this->assertTrue(NoDoubleBookingConstraint::exists());
        $this->assertSame(0, Reservation::query()->count());
    }

    public function test_unprotected_race_demo_still_shows_the_version_1_bug_in_memory(): void
    {
        $this->assertSame(0, Artisan::call('hotel:demo', ['--race' => true, '--unprotected' => true]));

        $this->assertStringContainsString('Double booking! Both requests checked before either one saved.', Artisan::output());
        $this->assertTrue(NoDoubleBookingConstraint::exists());
        $this->assertSame(0, Reservation::query()->count());
    }
}
PHP_EOF
echo "Wrote tests/Feature/HotelDemoCommandTest.php"

# replace FILE OLD NEW: exact text, once; says so if the text is not found
replace() {
  local file="$1"
  [ -f "$file" ] || { echo "  skip $file (missing)"; return 0; }
  if OLD="$2" NEW="$3" perl -0 -e 'local $/; my $s = <STDIN>; exit(index($s, $ENV{OLD}) >= 0 ? 0 : 1)' < "$file"; then
    OLD="$2" NEW="$3" perl -0pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/' "$file"
    echo "  updated $file"
  else
    echo "  $file: text not found (already updated?), unchanged"
  fi
}

replace app/Hotel/Reservations/Internal/NoDoubleBookingConstraint.php \
  "Run \`php artisan hotel:demo\` (it clears all reservations) '
                . 'or cancel one booking of each pair, then migrate again.'" \
  "Cancel one booking of each pair (a real hotel phones one guest), '
                . 'or on a development database run \`php artisan migrate:fresh --seed\`, then migrate again.'"

replace docs/requirements.md \
  "(after \`php artisan hotel:demo --race\`)" \
  "(after request 2 of docs/api-check.md, or run \`bash check.sh\`)"

replace docs/p09-protect-the-last-seat.md \
  "Run \`php artisan hotel:demo\` (clears all reservations), then migrate again." \
  "Cancel one booking of each pair (or, on a development database, \`php artisan migrate:fresh --seed\`), then migrate again."

replace docs/p09-protect-the-last-seat.md \
  "php artisan hotel:race --strategy=all --without-constraint --pairs=100   # only the strategy protects
" \
  ""

replace docs/p09-protect-the-last-seat.md \
  "php artisan hotel:demo --race                             # old Fiber demo of the v1 bug
\`\`\`" \
  "php artisan hotel:demo --race                             # in memory: \"Only one guest has R7.\"
php artisan hotel:demo --race --unprotected               # in memory: the version 1 bug, \"Double booking!\"
\`\`\`

The runs \"constraint OFF\" in section 4 were a P09 experiment. After it, the option
\`--without-constraint\` was removed: no app command drops the constraint any more (ADR-003)."

replace docs/adr-003-booking-concurrency.md \
  "  - \`hotel:demo --race\` and \`hotel:race --without-constraint\` drop the
    constraint on the real database for their run, so the app itself still has
    a path that lifts the rule." \
  "  - (Fixed after P09) \`hotel:demo\` now runs on the list store, and
    \`hotel:race\` no longer has \`--without-constraint\`: no app command lifts
    the rule any more. Only the tests drop it, in the test database."

if [ -f docs/design-notes.md ] && ! grep -q "## Demos after P09" docs/design-notes.md; then
  cat >> docs/design-notes.md <<'EOF'

## Demos after P09
- `php artisan hotel:demo`: the nine lines, on the list store (in memory). It no longer deletes reservations in PostgreSQL.
- `php artisan hotel:demo --race`: "Only one guest has R7." (it used to say "Double booking!").
  The list store checks and saves with no gap in between: that is its in-process lock.
- `php artisan hotel:demo --race --unprotected`: the version 1 bug, still "Double booking!", in memory only.
- No app command drops the constraint any more: `hotel:race --without-constraint` was removed,
  and `hotel:race` asks before it deletes reservations (`--force` skips the question).
- Tests: 2 more (tests/Feature/HotelDemoCommandTest.php).
EOF
  echo "  updated docs/design-notes.md"
fi

echo
echo "Done. Now check:"
echo "  php artisan test                 # all green, 2 tests more than before"
echo "  php artisan hotel:demo --race    # Only one guest has R7."
echo "  git diff --stat"
