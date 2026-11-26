#!/usr/bin/env bash
# Fixes 6-12 in one go (after fix-1, fix-2 and fix-3-4-5).
#
#  6 · docs/interleaving.md: the doubled "Step 3 and 4" section removed; the trace gets rows 7 and 8
#      (the two answers), so it has the eight rows P09 Step 2 asks for.
#  7 · docs/cache-experiment.md: the doubled "Note on the cache run" removed.
#  8 · docs/design-notes.md: P03/P04 mapping tables marked as old paths; P09 test count corrected
#      (55, 203 assertions); "After (P08, measured)" moved into the P08 section; rule 4 added.
#  9 · docs/contexts.md: code names in the Words table match the modules (App\Hotel\...).
# 10 · A cache hit now answers from the copy alone ("R7:Standard,R8:Deluxe"); it used to read
#      the rooms table on every hit. A copy in the old format ("R7,R8") is treated as a miss.
#      Tests: 2 more in tests/Feature/AvailabilityCacheApiTest.php.
# 11 · New border check in tests/Unit/HttpBorderTest.php: outside the modules only app/Providers
#      (the wiring) and app/Console (demo, race) may name Internal code.
# 12 · Nothing to change: Guest::firstOrCreate already falls back to createOrFirst, which catches
#      the unique-email race (two first bookings with the same new email at the same moment).
#
# Usage, from the project folder (the one that contains 'artisan'):
#   bash fix-6-12.sh
# Undo: git checkout -- .
# Works on macOS (bash 3.2) and Linux.

set -euo pipefail

if [ ! -f artisan ] || [ ! -f app/Api/AvailabilityCache.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi

if ! grep -q "TooMuchContention" app/Http/Controllers/HotelApiController.php; then
  echo "Apply fix-3-4-5.sh first (this script builds on its HotelApiController.php)."
  exit 1
fi

CHANGED="app/Http/Controllers/HotelApiController.php app/Api/AvailabilityCache.php tests/Feature/AvailabilityCacheApiTest.php tests/Unit/HttpBorderTest.php docs/interleaving.md docs/cache-experiment.md docs/design-notes.md docs/contexts.md"
if ! git diff --quiet -- $CHANGED 2>/dev/null; then
  echo "Some of these files have uncommitted changes. Commit (fix-1 ... fix-3-4-5) or stash them first:"
  git diff --stat -- $CHANGED
  exit 1
fi

cat > app/Http/Controllers/HotelApiController.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Http\Controllers;

use App\Api\AvailabilityCache;
use App\Api\Stats;
use App\Hotel\Reservations\BookingOutcome;
use App\Hotel\Reservations\BookingResult;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Http\Problem;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Http\Response;

final class HotelApiController extends Controller
{
    private const FIELDS = ['guestName', 'guestEmail', 'room', 'checkIn', 'checkOut'];

    private const BODY_DETAIL = 'The body must be JSON with guestName, guestEmail, room, checkIn and checkOut.';

    private const DATE_DETAIL = 'checkIn and checkOut must be dates such as 2026-11-12.';

    private const STAY_DETAIL = 'checkOut must be after checkIn.';

    private const BUSY_DETAIL = 'Too many bookings for this room at the same moment. Nothing was saved; try again.';

    public function __construct(
        private readonly BookingService $booking,
        private readonly RoomCatalog $rooms,
        private readonly Stats $stats,
        private readonly AvailabilityCache $cache,
    ) {
    }

    public function stats(): JsonResponse
    {
        return response()->json($this->stats->asArray());
    }

    public function availability(Request $request): JsonResponse
    {
        $checkIn = self::parseDate($request->query('checkIn'));
        $checkOut = self::parseDate($request->query('checkOut'));

        if ($checkIn === null || $checkOut === null) {
            return Problem::response(400, 'InvalidDates', self::DATE_DETAIL);
        }

        $stay = new DateRange($checkIn, $checkOut);

        if (! $stay->isValid()) {
            return Problem::response(400, 'InvalidDates', self::STAY_DETAIL);
        }

        $limit = $request->query('limit', '20');

        if (! is_string($limit) || preg_match('/^[0-9]{1,3}$/D', $limit) !== 1 || (int) $limit < 1 || (int) $limit > 100) {
            return Problem::response(400, 'InvalidRequest', 'limit must be a whole number from 1 to 100.');
        }

        $after = $request->query('after', '');
        $after = is_string($after) ? $after : '';

        $this->stats->add('searches');

        $useCache = (bool) config('hotel.cache');
        $key = $this->cache->key($checkIn, $checkOut);
        // A hit answers from the copy alone (number and type of each free room): PostgreSQL is not asked at all.
        $free = $useCache ? AvailabilityCache::decodeRooms($this->cache->get($key)) : null;

        if ($free !== null) {
            $this->stats->add('cacheHits');
        } else {
            $free = $this->booking->findFreeRooms($stay);

            if ($useCache) {
                $this->stats->add('cacheMisses');
                $this->cache->set($key, AvailabilityCache::encodeRooms($free));
            }
        }

        $rest = $free
            ->filter(fn (Room $room): bool => strcmp((string) $room->number, $after) > 0)
            ->sortBy(fn (Room $room): string => (string) $room->number, SORT_STRING)
            ->values();
        $page = $rest->take((int) $limit)->values();

        return response()->json([
            'checkIn' => $request->query('checkIn'),
            'checkOut' => $request->query('checkOut'),
            'rooms' => $page->map(fn (Room $room): array => ['number' => $room->number, 'type' => $room->type])->all(),
            'next' => $rest->count() > $page->count() ? $page->last()->number : null,
        ]);
    }

    public function reserve(Request $request): JsonResponse
    {
        $body = $request->isJson() ? $request->json()->all() : [];

        foreach (self::FIELDS as $field) {
            if (! is_string($body[$field] ?? null) || $body[$field] === '') {
                return Problem::response(400, 'InvalidRequest', self::BODY_DETAIL);
            }
        }

        $checkIn = self::parseDate($body['checkIn']);
        $checkOut = self::parseDate($body['checkOut']);

        if ($checkIn === null || $checkOut === null) {
            return Problem::response(400, 'InvalidDates', self::DATE_DETAIL);
        }

        $room = $this->rooms->all()->first(fn (Room $candidate): bool => $candidate->number === $body['room']);

        if ($room === null) {
            return Problem::response(400, 'UnknownRoom', 'There is no room ' . $body['room'] . '.');
        }

        $guest = Guest::query()->firstOrCreate(
            ['email' => $body['guestEmail']],
            ['name' => $body['guestName']],
        );

        try {
            $result = $this->booking->reserve($guest, $room, new DateRange($checkIn, $checkOut));
        } catch (TooMuchContention) {
            // P09: the room was too busy to decide (lock_timeout, deadlock, or every optimistic attempt lost).
            // Nothing was saved, so the guest may simply try again.
            return Problem::response(503, 'Busy', self::BUSY_DETAIL)->header('Retry-After', '1');
        }

        if ($result->isAccepted()) {
            $this->cache->invalidate(); // after the booking is saved in PostgreSQL
        }

        return $this->toHttp($result);
    }

    public function cancel(string $id): JsonResponse|Response
    {
        if (! $this->booking->cancel($id)) {
            return Problem::response(404, 'NotFound', 'There is no confirmed reservation ' . $id . '.');
        }

        $this->cache->invalidate(); // after the cancel is saved in PostgreSQL

        return response()->noContent();
    }

    private function toHttp(BookingResult $result): JsonResponse
    {
        return match ($result->outcome) {
            BookingOutcome::Accepted => response()->json([
                'id' => $result->reservationCode,
                'status' => 'Confirmed',
                'notificationFailed' => $result->notificationFailed,
            ], 201),
            BookingOutcome::Unavailable => Problem::response(409, 'Unavailable', 'The room is booked for at least one night of this stay.'),
            BookingOutcome::InvalidDates => Problem::response(400, 'InvalidDates', self::STAY_DETAIL),
        };
    }

    private static function parseDate(mixed $text): ?string
    {
        if (! is_string($text) || preg_match('/^([0-9]{4})-([0-9]{2})-([0-9]{2})$/D', $text, $parts) !== 1) {
            return null;
        }

        return checkdate((int) $parts[2], (int) $parts[3], (int) $parts[1]) ? $text : null;
    }
}
FILE_EOF
echo "Wrote app/Http/Controllers/HotelApiController.php"

cat > app/Api/AvailabilityCache.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Api;

use App\Hotel\Rooms\Room;
use Illuminate\Support\Collection;

/**
 * The cache for the free-room search (P08): cache-aside, with a TTL and a version.
 * PostgreSQL is the source of truth. The cache keeps copies of search answers for 30 seconds:
 * the free rooms of one stay with their types, such as "R7:Standard,R8:Deluxe", so a hit needs no database
 * question at all. Booking and cancelling never read the cache.
 */
final class AvailabilityCache
{
    public const TTL_SECONDS = 30;

    public const VERSION_KEY = 'availability:version';

    public function __construct(private readonly KeyValueStore $store)
    {
    }

    /** The version is part of the key, so raising it makes every older copy unreachable. */
    public function key(string $checkIn, string $checkOut): string
    {
        $version = $this->store->get(self::VERSION_KEY) ?? '0';

        return 'availability:v' . $version . ':' . $checkIn . ':' . $checkOut;
    }

    public function get(string $key): ?string
    {
        return $this->store->get($key);
    }

    public function set(string $key, string $roomNumbers): void
    {
        $this->store->set($key, $roomNumbers, self::TTL_SECONDS);
    }

    /** @param iterable<Room> $rooms  ->  "R7:Standard,R8:Deluxe" (sorted by number; "" when no room is free) */
    public static function encodeRooms(iterable $rooms): string
    {
        $entries = [];

        foreach ($rooms as $room) {
            $entries[(string) $room->number] = $room->number . ':' . $room->type;
        }

        ksort($entries, SORT_STRING);

        return implode(',', $entries);
    }

    /**
     * "R7:Standard,R8:Deluxe" -> the rooms, as values only (they are not read from the database).
     * Null for a miss, and also for a copy in the old format ("R7,R8", before the types were kept):
     * the caller then asks PostgreSQL and writes a new copy.
     *
     * @return Collection<int, Room>|null
     */
    public static function decodeRooms(?string $copy): ?Collection
    {
        if ($copy === null) {
            return null;
        }

        $rooms = new Collection();

        foreach ($copy === '' ? [] : explode(',', $copy) as $entry) {
            $parts = explode(':', $entry, 2);

            if (count($parts) !== 2) {
                return null; // old format: treat as a miss
            }

            $rooms->push(new Room(['number' => $parts[0], 'type' => $parts[1]]));
        }

        return $rooms;
    }

    /** A booking or a cancellation changed what is free: every cached search is now out of date. */
    public function invalidate(): void
    {
        $this->store->increment(self::VERSION_KEY);
    }
}
FILE_EOF
echo "Wrote app/Api/AvailabilityCache.php"

cat > tests/Feature/AvailabilityCacheApiTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Api\AvailabilityCache;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

/** P08: the search is answered by the cache, a change makes it fresh, and booking never reads the cache. */
final class AvailabilityCacheApiTest extends TestCase
{
    use DatabaseTruncation;

    private const SEARCH = '/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14';

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
    }

    public function test_the_second_search_is_answered_by_the_cache(): void
    {
        $first = $this->getJson(self::SEARCH)->assertOk()->getContent();
        $second = $this->getJson(self::SEARCH)->assertOk()->getContent();

        $this->assertSame($first, $second);
        $this->getJson('/stats')->assertOk()->assertExactJson([
            'searches' => 2,
            'databaseQueries' => 2,
            'cacheHits' => 1,
            'cacheMisses' => 1,
        ]);
    }

    /** A hit is answered from the copy alone: not even the rooms table is read. */
    public function test_a_cache_hit_asks_postgresql_nothing(): void
    {
        $miss = $this->getJson(self::SEARCH)->assertOk()->getContent();

        $queries = 0;
        DB::listen(function () use (&$queries): void {
            $queries++;
        });

        $hit = $this->getJson(self::SEARCH)->assertOk()->getContent();

        $this->assertSame($miss, $hit);
        $this->assertSame(0, $queries, 'a cache hit must not send any SQL');
    }

    /** A copy written before the room types were kept ("R7,R8") is treated as a miss, not shown without types. */
    public function test_a_copy_in_the_old_format_is_a_miss(): void
    {
        $cache = $this->app->make(AvailabilityCache::class);
        $cache->set($cache->key('2026-11-12', '2026-11-14'), 'R7,R8');

        $this->getJson(self::SEARCH)->assertOk()->assertJsonPath('rooms.0.type', 'Standard');
        $this->assertSame('R7:Standard,R8:Deluxe', $cache->get($cache->key('2026-11-12', '2026-11-14')));
    }

    public function test_a_booking_and_a_cancel_make_the_next_search_fresh(): void
    {
        $this->getJson(self::SEARCH)->assertJsonCount(2, 'rooms');

        $this->postJson('/reservations', $this->body('Maya', '2026-11-12', '2026-11-14'))->assertStatus(201);
        $this->getJson(self::SEARCH)->assertJsonCount(1, 'rooms')->assertJsonPath('rooms.0.number', 'R8');

        $this->deleteJson('/reservations/R101')->assertNoContent();
        $this->getJson(self::SEARCH)->assertJsonCount(2, 'rooms');
    }

    public function test_booking_never_reads_the_cache(): void
    {
        $this->postJson('/reservations', $this->body('Maya', '2026-11-12', '2026-11-14'))->assertStatus(201);

        // A wrong copy: it says R7 is free, although Maya has it.
        $cache = $this->app->make(AvailabilityCache::class);
        $cache->set($cache->key('2026-11-12', '2026-11-14'), 'R7:Standard,R8:Deluxe');

        $this->getJson(self::SEARCH)->assertJsonCount(2, 'rooms'); // the search shows the old copy
        $this->postJson('/reservations', $this->body('Omar', '2026-11-13', '2026-11-15'))
            ->assertStatus(409)
            ->assertJsonPath('title', 'Unavailable'); // the booking asks PostgreSQL
    }

    /** @return array<string, string> */
    private function body(string $name, string $checkIn, string $checkOut): array
    {
        return [
            'guestName' => $name,
            'guestEmail' => strtolower($name) . '@example.com',
            'room' => 'R7',
            'checkIn' => $checkIn,
            'checkOut' => $checkOut,
        ];
    }
}
FILE_EOF
echo "Wrote tests/Feature/AvailabilityCacheApiTest.php"

cat > tests/Unit/HttpBorderTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Unit;

use PHPUnit\Framework\TestCase;

/** The fourth border: the HTTP API and the cache code may use the modules' public contracts, never their Internal code. */
final class HttpBorderTest extends TestCase
{
    public function test_the_http_api_uses_only_the_public_contracts_of_the_modules(): void
    {
        $root = dirname(__DIR__, 2);
        $files = array_merge(
            glob($root . '/app/Http/{*,*/*}.php', GLOB_BRACE) ?: [],
            glob($root . '/app/Api/*.php') ?: [],
        );
        $violations = [];

        foreach ($files as $file) {
            if (preg_match_all('/App\\\\Hotel\\\\\w+\\\\Internal\\\\\w+/', (string) file_get_contents($file), $matches) > 0) {
                foreach ($matches[0] as $name) {
                    $violations[] = substr($file, strlen($root) + 1) . ' uses ' . $name;
                }
            }
        }

        $this->assertGreaterThan(0, count($files), 'No PHP files found in app/Http and app/Api');
        $this->assertSame([], $violations);
    }

    /**
     * P06 rule, written down after P09: outside the modules, only the wiring (app/Providers) and the
     * console tools (app/Console: the demo, the race and their helpers, the PHP version of Program.cs)
     * may name a module's Internal code. Everything else in app/, routes/ and tools/ uses public contracts.
     */
    public function test_only_the_wiring_and_the_console_tools_name_internal_code(): void
    {
        $root = dirname(__DIR__, 2);
        $allowed = ['app/Hotel/', 'app/Providers/', 'app/Console/'];
        $violations = [];
        $checked = 0;

        foreach (['app', 'routes', 'tools'] as $folder) {
            if (! is_dir($root . '/' . $folder)) {
                continue;
            }

            $files = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($root . '/' . $folder, \FilesystemIterator::SKIP_DOTS));

            foreach ($files as $file) {
                $shown = str_replace('\\', '/', substr($file->getPathname(), strlen($root) + 1));

                if (! $file->isFile() || $file->getExtension() !== 'php') {
                    continue;
                }

                foreach ($allowed as $prefix) {
                    if (str_starts_with($shown, $prefix)) {
                        continue 2;
                    }
                }

                $checked++;

                if (preg_match_all('/App\\\\Hotel\\\\\w+\\\\Internal\\\\\w+/', (string) file_get_contents($file->getPathname()), $matches) > 0) {
                    foreach ($matches[0] as $name) {
                        $violations[] = $shown . ' uses ' . $name;
                    }
                }
            }
        }

        $this->assertGreaterThan(0, $checked, 'No PHP files found outside the modules');
        $this->assertSame([], $violations);
    }
}
FILE_EOF
echo "Wrote tests/Unit/HttpBorderTest.php"

# replace FILE OLD NEW: exact text, once; says so if the text is not found
replace() {
  local file="$1"
  [ -f "$file" ] || { echo "  skip $file (missing)"; return 0; }
  if OLD="$2" perl -0 -e 'local $/; my $s = <STDIN>; exit(index($s, $ENV{OLD}) >= 0 ? 0 : 1)' < "$file"; then
    OLD="$2" NEW="$3" perl -0pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/' "$file"
    echo "  updated $file"
  else
    echo "  $file: text not found (already updated?), unchanged"
  fi
}

# dedupe FILE HEADING: keep the first section with this heading, drop the second copy
dedupe() {
  local file="$1"
  H="$2" perl -0pi -e '
    my $h = "\n" . $ENV{H} . "\n";
    my $i = index($_, $h);
    my $j = $i >= 0 ? index($_, $h, $i + 1) : -1;
    if ($j > $i) {
      my $k = index($_, "\n## ", $j + 1);
      $_ = $k > $j ? substr($_, 0, $j) . substr($_, $k) : substr($_, 0, $j) . "\n";
    }' "$file"
  echo "  $file: one \"$2\" section"
}

# ---- 6 · interleaving.md ----
dedupe docs/interleaving.md "## Step 3 and 4: a lock inside the app"
if ! grep -q '^| 7 |' docs/interleaving.md; then
  replace docs/interleaving.md \
    "| 6 | | \`INSERT\` R102 (autocommit) | R101 and R102 both Confirmed for the same nights |" \
    "| 6 | | \`INSERT\` R102 (autocommit) | R101 and R102 both Confirmed for the same nights |
| 7 | answers \`201 Created\` R101 | | unchanged |
| 8 | | answers \`201 Created\` R102 | R7 is double-booked for 12-14 Nov: R3 is broken |"
fi

# ---- 7 · cache-experiment.md ----
dedupe docs/cache-experiment.md "## Note on the cache run"
if ! grep -q "Fixed after P09: a cache hit" docs/cache-experiment.md; then
  cat >> docs/cache-experiment.md <<'EOF'

Fixed after P09: a cache hit used to read the rooms table to find each free room's type, so a "hit"
still asked PostgreSQL one question. The copy now keeps the types ("R7:Standard,R8:Deluxe"), and a hit
sends no SQL at all (test_a_cache_hit_asks_postgresql_nothing). The measurements above were taken before.
EOF
  echo "  updated docs/cache-experiment.md"
fi

# ---- 8 · design-notes.md ----
replace docs/design-notes.md \
  "## Laravel mapping
| Diagram class" \
  "## Laravel mapping
Paths as of P03. Since P06 these classes live in the four modules under app/Hotel/ (see \"Modules\" under P06).

| Diagram class"
replace docs/design-notes.md \
  "## Laravel mapping (after P04)
| Diagram class" \
  "## Laravel mapping (after P04)
Paths as of P04. Since P06 these classes live in the four modules under app/Hotel/ (see \"Modules\" under P06).

| Diagram class"
replace docs/design-notes.md "- Tests: 52 green (195 assertions)." "- Tests: 55 green (203 assertions)."
replace docs/design-notes.md \
  "3. Payments and Notifications do not depend on Reservations: the arrows point one way." \
  "3. Payments and Notifications do not depend on Reservations: the arrows point one way.
4. Outside the modules, only the wiring (app/Providers) and the console tools (app/Console) may name Internal
   code; app/Http, app/Api, routes and tools use public contracts (tests/Unit/HttpBorderTest.php, added after P09)."

# move "## After (P08, measured)" from the P09 notes to the end of the P08 notes
perl -0pi -e '
  my $h = "\n## After (P08, measured)\n";
  my $i = index($_, $h);
  my $p09 = index($_, "\n# P09 design notes");
  if ($i > $p09 && $p09 >= 0) {
    my $k = index($_, "\n## ", $i + 1);
    my $block = substr($_, $i, $k - $i);
    $_ = substr($_, 0, $i) . substr($_, $k);
    $block =~ s/\n+\z/\n/;
    $p09 = index($_, "\n# P09 design notes");
    $_ = substr($_, 0, $p09) . $block . substr($_, $p09);
  }' docs/design-notes.md
echo "  docs/design-notes.md: \"After (P08, measured)\" is in the P08 notes"

if ! grep -q "## Fixes 6-12 after P09" docs/design-notes.md; then
  cat >> docs/design-notes.md <<'EOF'

## Fixes 6-12 after P09
- A cache hit answers from the copy alone ("R7:Standard,R8:Deluxe"): no SQL at all. It used to read the rooms table.
  A copy in the old format ("R7,R8") is treated as a miss.
- Border rule 4: only app/Providers and app/Console may name Internal code outside the modules (HttpBorderTest).
- Two first bookings with the same new email at the same moment: no fix needed, Guest::firstOrCreate falls back to
  createOrFirst, which catches the unique violation and reads the row the other request created.
- Docs: doubled sections removed, the interleaving trace has its eight rows, old paths marked, code names updated.
- Tests: 64 green (after fix-1 ... fix-6-12).
EOF
  echo "  updated docs/design-notes.md"
fi

# ---- 9 · contexts.md ----
replace docs/contexts.md "| App\\Models\\Guest (name, email) |" "| App\\Hotel\\Reservations\\Guest (name, email) |"
replace docs/contexts.md "| App\\Models\\Room (number, type) |" "| App\\Hotel\\Rooms\\Room (number, type) |"
replace docs/contexts.md "| App\\Models\\Reservation (code, guest, room, stay, status) |" "| App\\Hotel\\Reservations\\Reservation (code, guest, room, stay, status) |"
replace docs/contexts.md "| NotificationSender::sendConfirmation(\$reservation) |" "| NotificationSender::sendConfirmation(Confirmation) (App\\Hotel\\Notifications) |"

echo
echo "Done. Check:"
echo "  php artisan test     # 64 green (3 more than after fix-3-4-5)"
echo "  git diff --stat"
