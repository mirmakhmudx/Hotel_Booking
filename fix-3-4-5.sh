#!/usr/bin/env bash
# Fixes 3, 4 and 5 in one go.
#
# 3 · Every booking path answers cleanly when the database has the last word (ADR-003):
#     - 23P01 (the exclusion constraint refused the row) -> Unavailable / 409, in EVERY strategy
#       (it used to be only "atomic"; lock, optimistic and unprotected gave a 500)
#     - 55P03 (lock_timeout) and 40P01 (deadlock) -> TooMuchContention -> 503 Busy + Retry-After: 1
#     - TooMuchContention (optimistic lost every attempt) -> 503 Busy, no longer a 500
#     - docs/openapi.yaml 1.2.0: the 503 answer and the title Busy
#     - tests: NEW tests/Feature/RefusedSaveTest.php (4 tests); two old tests that expected a raw
#       database error now expect the clean answer
# 4 · docker-compose.yml gains Redis 8 (service "cache", P08 Step 2); .env.example now matches
#     docker compose: pgsql on 5433, hotel/hotel/hotel, CACHE_STORE=redis, REDIS_CLIENT=predis,
#     plus the HOTEL_* settings. Your own .env is NOT touched.
# 5 · NEW tools/api-check.sh: runs the ten requests of docs/api-check.md including the restart
#     check, compares every answer exactly, writes ✓/✗ into docs/api-check.md and fills the
#     restart TODO in docs/design-notes.md. The script offers to run it at the end.
#
# Usage, from the project folder (the one that contains 'artisan'), after fix-1 and fix-2:
#   bash fix-3-4-5.sh
# Undo: git checkout -- . && rm -f tests/Feature/RefusedSaveTest.php tools/api-check.sh
# Works on macOS (bash 3.2) and Linux.

set -euo pipefail

if [ ! -f artisan ] || [ ! -f app/Hotel/Reservations/Internal/EloquentReservationStore.php ]; then
  echo "Run this from the project folder (the one that contains 'artisan')."
  exit 2
fi

CHANGED="app/Hotel/Reservations/Internal/EloquentReservationStore.php app/Hotel/Reservations/TooMuchContention.php app/Http/Controllers/HotelApiController.php docs/openapi.yaml tests/Feature/BookingServiceTest.php tests/Feature/ConcurrentBookingTest.php docker-compose.yml .env.example"
if ! git diff --quiet -- $CHANGED 2>/dev/null; then
  echo "Some of these files have uncommitted changes. Commit (for example fix-1 and fix-2) or stash them first:"
  git diff --stat -- $CHANGED
  exit 1
fi

mkdir -p tests/Feature tools

cat > app/Hotel/Reservations/Internal/EloquentReservationStore.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations\Internal;

use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Reservations\ReservationStatus;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;
use Illuminate\Database\Eloquent\Collection;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;

/**
 * PostgreSQL implementation of the store.
 *
 * The overlap rule is NOT repeated in SQL: we load the room's reservations and ask each one
 * Reservation::blocks(), which asks DateRange::overlaps(). One rule, one place.
 *
 * P09: placeIfFree() is the only safe way to book. The exclusion constraint
 * (NoDoubleBookingConstraint) is the last line of defence for every strategy.
 */
final class EloquentReservationStore implements ReservationStore
{
    private const MAX_ATTEMPTS = 3;

    public function count(): int
    {
        return Reservation::query()->count();
    }

    public function hasOverlap(Room $room, DateRange $stay): bool
    {
        return $this->reservationsOf($room)
            ->contains(fn (Reservation $row): bool => $row->blocks($room, $stay));
    }

    public function save(Reservation $reservation): void
    {
        $reservation->save();
    }

    public function find(string $code): ?Reservation
    {
        $id = Reservation::idFromCode($code);

        if ($id === null) {
            return null;
        }

        return Reservation::query()->with(['guest', 'room'])->find($id);
    }

    public function countConfirmed(Room $room, DateRange $stay): int
    {
        return $this->reservationsOf($room)
            ->filter(fn (Reservation $row): bool => $row->blocks($room, $stay))
            ->count();
    }

    /**
     * Every strategy ends here, so every strategy answers the same way when the database has the last word:
     * - 23P01, the exclusion constraint refused the row: the night is taken, so "not saved" (false -> Unavailable).
     * - 55P03 (lock_timeout) or 40P01 (deadlock): nothing was saved, the room is busy right now -> TooMuchContention.
     * A transaction around the failed statement has already been rolled back by DB::transaction().
     */
    public function placeIfFree(Reservation $reservation, ConcurrencyStrategy $strategy, Pause $pause): bool
    {
        try {
            return match ($strategy) {
                ConcurrencyStrategy::Unprotected => $this->unprotected($reservation, $pause),
                ConcurrencyStrategy::AtomicInsert => $this->atomicInsert($reservation, $pause),
                ConcurrencyStrategy::Optimistic => $this->optimistic($reservation, $pause),
                ConcurrencyStrategy::RowLock => $this->rowLock($reservation, $pause),
            };
        } catch (QueryException $failure) {
            if ($this->isExclusionViolation($failure)) {
                $reservation->exists = false;
                $reservation->setAttribute('id', null);

                return false;
            }

            if ($this->isLockTimeout($failure) || $this->isDeadlock($failure)) {
                throw new TooMuchContention(
                    'Room ' . $reservation->room_id . ' is busy with another booking right now; nothing was saved.',
                    0,
                    $failure,
                );
            }

            throw $failure;
        }
    }

    /** Version 1, kept to show the bug: check ... gap ... save. */
    private function unprotected(Reservation $reservation, Pause $pause): bool
    {
        if ($this->hasOverlap($this->roomOf($reservation), $reservation->stay())) {
            return false;
        }

        $pause->wait();
        $reservation->save();

        return true;
    }

    /**
     * Repair 1 · atomic conditional insert: the check and the save are ONE statement, so there is no
     * gap in our code. Honest limit: under READ COMMITTED two such statements that run at the same
     * instant can both see "no clash" (neither sees the other's uncommitted row). What stops the
     * second one is the exclusion constraint: it waits for the first, then refuses (23P01).
     * That refusal is treated as "taken".
     * Found while testing: two truly simultaneous inserts can also DEADLOCK on the constraint (40P01).
     * PostgreSQL rolls one back; that is safe to repeat, and the repeat sees the committed winner.
     */
    private function atomicInsert(Reservation $reservation, Pause $pause): bool
    {
        $pause->wait(); // a slow request BEFORE the statement changes nothing: the statement itself decides

        $stay = $reservation->stay();

        $attempt = 0;

        do {
            $attempt++;
            $retry = false;

            try {
                $rows = DB::select(<<<'SQL'
                    INSERT INTO reservations (guest_id, room_id, check_in, check_out, status, created_at, updated_at)
                    SELECT ?::bigint, ?::bigint, ?::date, ?::date, ?::varchar, NOW(), NOW()
                    WHERE NOT EXISTS (
                        SELECT 1 FROM reservations
                        WHERE room_id = ?::bigint AND status = ?::varchar
                          AND check_in < ?::date AND check_out > ?::date
                    )
                    RETURNING id
                    SQL, [
                    $reservation->guest_id,
                    $reservation->room_id,
                    $stay->checkIn->toDateString(),
                    $stay->checkOut->toDateString(),
                    ReservationStatus::Confirmed->value,
                    $reservation->room_id,
                    ReservationStatus::Confirmed->value,
                    $stay->checkOut->toDateString(),
                    $stay->checkIn->toDateString(),
                ]);
            } catch (QueryException $failure) {
                if ($this->isExclusionViolation($failure)) {
                    return false;
                }

                if (! $this->isDeadlock($failure) || $attempt >= self::MAX_ATTEMPTS) {
                    throw $failure;
                }

                $retry = true; // we were the deadlock victim and were rolled back: ask again, the winner is committed by now
            }
        } while ($retry);

        if ($rows === []) {
            return false;
        }

        $reservation->setAttribute('id', (int) $rows[0]->id);
        $reservation->exists = true;
        $reservation->syncOriginal();

        return true;
    }

    /**
     * Repair 2 · optimistic version check: read the room's version, check, then bump the version in the
     * same transaction as the save, but only WHERE version is still the one we read. Zero rows changed
     * means someone booked this room in between: read again, check again (retry).
     */
    private function optimistic(Reservation $reservation, Pause $pause): bool
    {
        $room = $this->roomOf($reservation);
        $stay = $reservation->stay();

        for ($attempt = 1; $attempt <= self::MAX_ATTEMPTS; $attempt++) {
            $version = (int) DB::table('rooms')->where('id', $reservation->room_id)->value('version');

            if ($this->hasOverlap($room, $stay)) {
                return false;
            }

            $pause->wait();

            $saved = DB::transaction(function () use ($reservation, $version): bool {
                $bumped = DB::table('rooms')
                    ->where('id', $reservation->room_id)
                    ->where('version', $version)
                    ->update(['version' => $version + 1]);

                if ($bumped === 0) {
                    return false; // conflict: another booking changed this room first
                }

                $reservation->save();

                return true;
            });

            if ($saved) {
                return true;
            }
        }

        throw new TooMuchContention('Room ' . $reservation->room_id . ' changed on every one of ' . self::MAX_ATTEMPTS . ' attempts.');
    }

    /**
     * Repair 3 · short row-lock transaction: lock the room's row, check, save, commit.
     * A second request for the same room waits at the lock, then checks AFTER the first one committed,
     * so it sees the new booking. Keep the transaction short: nothing slow (email!) happens inside it.
     */
    private function rowLock(Reservation $reservation, Pause $pause): bool
    {
        $room = $this->roomOf($reservation);
        $stay = $reservation->stay();

        return DB::transaction(function () use ($reservation, $room, $stay, $pause): bool {
            DB::statement("SET LOCAL lock_timeout = '5s'"); // never wait forever
            DB::table('rooms')->where('id', $reservation->room_id)->lockForUpdate()->first();

            if ($this->hasOverlap($room, $stay)) {
                return false;
            }

            $pause->wait();
            $reservation->save();

            return true;
        });
    }

    private function roomOf(Reservation $reservation): Room
    {
        return (new Room())->forceFill(['id' => $reservation->room_id]);
    }

    private function isExclusionViolation(QueryException $failure): bool
    {
        return (string) $failure->getCode() === NoDoubleBookingConstraint::SQLSTATE
            || str_contains($failure->getMessage(), NoDoubleBookingConstraint::NAME);
    }

    /** SQLSTATE 55P03: the lock was not granted within lock_timeout (5 s in rowLock). */
    private function isLockTimeout(QueryException $failure): bool
    {
        return (string) $failure->getCode() === '55P03';
    }

    /** SQLSTATE 40P01: PostgreSQL picked this statement as the deadlock victim and rolled it back. */
    private function isDeadlock(QueryException $failure): bool
    {
        return (string) $failure->getCode() === '40P01';
    }

    /** @return Collection<int, Reservation> */
    private function reservationsOf(Room $room): Collection
    {
        return Reservation::query()->where('room_id', $room->getKey())->get();
    }
}
FILE_EOF
echo "Wrote app/Hotel/Reservations/Internal/EloquentReservationStore.php"

cat > app/Hotel/Reservations/TooMuchContention.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

use RuntimeException;

/**
 * The room was too busy to decide right now, and nothing was saved. The room may still be free.
 * Thrown when the optimistic strategy lost every attempt, when the row lock was not granted within
 * lock_timeout (SQLSTATE 55P03), or when PostgreSQL chose this booking as a deadlock victim (40P01).
 * The HTTP API answers 503 Busy with Retry-After: the guest may simply try again.
 */
final class TooMuchContention extends RuntimeException
{
}
FILE_EOF
echo "Wrote app/Hotel/Reservations/TooMuchContention.php"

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
        $cached = $useCache ? $this->cache->get($key) : null;

        if ($cached !== null) {
            $this->stats->add('cacheHits');
            $numbers = $cached === '' ? [] : explode(',', $cached);
            $free = $this->rooms->all()->filter(fn (Room $room): bool => in_array($room->number, $numbers, true));
        } else {
            $free = $this->booking->findFreeRooms($stay);

            if ($useCache) {
                $this->stats->add('cacheMisses');
                $this->cache->set($key, $free->pluck('number')->sort(fn (string $a, string $b): int => strcmp($a, $b))->implode(','));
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

cat > docs/openapi.yaml <<'FILE_EOF'
openapi: 3.1.0
info:
  title: Hotel booking API
  version: 1.2.0
  description: Search free rooms, book a room, cancel a booking. Errors use problem details (RFC 9457).
servers:
  - url: http://localhost:5080
paths:
  /rooms/availability:
    get:
      operationId: findFreeRooms
      summary: The rooms that are free for a stay (R1)
      description: The stay is half-open, check-in day included, check-out day excluded. Rooms come in text order, one page at a time (cursor pagination).
      parameters:
        - { name: checkIn, in: query, required: true, schema: { type: string, format: date }, example: "2026-11-12" }
        - { name: checkOut, in: query, required: true, schema: { type: string, format: date }, example: "2026-11-14" }
        - { name: limit, in: query, required: false, schema: { type: integer, minimum: 1, maximum: 100, default: 20 } }
        - { name: after, in: query, required: false, description: The last room number the client has seen., schema: { type: string }, example: R7 }
      responses:
        "200":
          description: One page of free rooms. next is the cursor for the next page, or null.
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Availability" }
              example: { checkIn: "2026-11-12", checkOut: "2026-11-14", rooms: [{ number: R7, type: Standard }, { number: R8, type: Deluxe }], next: null }
        "400":
          description: InvalidDates or InvalidRequest (bad limit).
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
  /reservations:
    post:
      operationId: reserve
      summary: Book a free room (R2, R3, R6)
      requestBody:
        required: true
        content:
          application/json:
            schema: { $ref: "#/components/schemas/NewReservation" }
            example: { guestName: Maya, guestEmail: maya@example.com, room: R7, checkIn: "2026-11-12", checkOut: "2026-11-14" }
      responses:
        "201":
          description: Booked. notificationFailed is true when the confirmation message could not be sent; the booking stays saved (R6).
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Reservation" }
              example: { id: R101, status: Confirmed, notificationFailed: false }
        "400":
          description: InvalidRequest, InvalidDates or UnknownRoom.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
        "409":
          description: Unavailable. The room is booked for at least one night of this stay.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
        "503":
          description: Busy. Too many bookings for this room at the same moment (lock timeout, deadlock or every optimistic attempt lost). Nothing was saved; try again after Retry-After seconds.
          headers:
            Retry-After:
              schema: { type: integer }
              example: 1
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
  /reservations/{id}:
    delete:
      operationId: cancel
      summary: Cancel a booking (R4)
      parameters:
        - { name: id, in: path, required: true, schema: { type: string }, example: R101 }
      responses:
        "204":
          description: Cancelled. The reservation is kept as history and no longer blocks the room.
        "404":
          description: There is no confirmed reservation with this id.
          content:
            application/problem+json:
              schema: { $ref: "#/components/schemas/Problem" }
  /stats:
    get:
      operationId: getStats
      summary: What the searches cost since the cache was last cleared
      description: Four counters for measuring the search. databaseQueries counts every question the reservation store sends to PostgreSQL.
      responses:
        "200":
          description: The four counters.
          content:
            application/json:
              schema: { $ref: "#/components/schemas/Stats" }
              example: { searches: 1000, databaseQueries: 2000, cacheHits: 0, cacheMisses: 0 }
  /openapi.yaml:
    get:
      operationId: getContract
      summary: This contract
      responses:
        "200":
          description: The OpenAPI document.
          content:
            application/yaml:
              schema: { type: string }
components:
  schemas:
    Room:
      type: object
      required: [number, type]
      properties:
        number: { type: string, example: R7 }
        type:
          type: string
          description: Catalog data from the rooms table, such as Standard or Deluxe. A new type needs no change to the API.
          example: Standard
    Availability:
      type: object
      required: [checkIn, checkOut, rooms, next]
      properties:
        checkIn: { type: string, format: date }
        checkOut: { type: string, format: date }
        rooms: { type: array, items: { $ref: "#/components/schemas/Room" } }
        next: { type: [string, "null"] }
    NewReservation:
      type: object
      required: [guestName, guestEmail, room, checkIn, checkOut]
      properties:
        guestName: { type: string, minLength: 1 }
        guestEmail: { type: string, minLength: 1 }
        room: { type: string, example: R7 }
        checkIn: { type: string, format: date }
        checkOut: { type: string, format: date }
    Reservation:
      type: object
      required: [id, status, notificationFailed]
      properties:
        id: { type: string, example: R101 }
        status: { type: string, enum: [Confirmed] }
        notificationFailed: { type: boolean }
    Problem:
      type: object
      required: [title, status, detail]
      properties:
        title:
          type: string
          enum: [Unavailable, InvalidDates, UnknownRoom, InvalidRequest, NotFound, Busy]
          description: The error's name. Clients compare this value; detail is a sentence for people and may change.
        status: { type: integer, example: 409 }
        detail: { type: string }
    Stats:
      type: object
      required: [searches, databaseQueries, cacheHits, cacheMisses]
      properties:
        searches: { type: integer, minimum: 0, description: Answers of GET /rooms/availability that reached the search. }
        databaseQueries: { type: integer, minimum: 0, description: Questions the reservation store sent to PostgreSQL. }
        cacheHits: { type: integer, minimum: 0, description: Searches answered from a copy in the cache. }
        cacheMisses: { type: integer, minimum: 0, description: Searches that found no copy and asked PostgreSQL. }
FILE_EOF
echo "Wrote docs/openapi.yaml"

cat > tests/Feature/BookingServiceTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\ReservationStatus;
use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Support\FiberPause;
use App\Hotel\Support\FiberScheduler;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Tests\TestCase;

/** Truncation (not transactions) is used so that ids restart and the first reservation is R101 again. */
final class BookingServiceTest extends TestCase
{
    use DatabaseTruncation;

    private BookingService $service;

    private ReservationStore $store;

    private EmailNotificationSender $email;

    private Room $r7;

    private Room $r8;

    private Guest $maya;

    private Guest $omar;

    private Guest $nora;

    protected function setUp(): void
    {
        parent::setUp();

        $this->r7 = Room::create(['number' => 'R7', 'type' => 'Standard']);
        $this->r8 = Room::create(['number' => 'R8', 'type' => 'Deluxe']);
        $this->maya = Guest::create(['name' => 'Maya', 'email' => 'maya@example.com']);
        $this->omar = Guest::create(['name' => 'Omar', 'email' => 'omar@example.com']);
        $this->nora = Guest::create(['name' => 'Nora', 'email' => 'nora@example.com']);

        $this->email = new EmailNotificationSender();
        $this->store = $this->app->make(ReservationStore::class);
        $this->service = $this->app->makeWith(BookingService::class, ['notifications' => $this->email]);
    }

    public function test_r1_empty_hotel_shows_all_rooms(): void
    {
        $free = $this->service->findFreeRooms($this->nov(12, 14));

        $this->assertSame(['R7', 'R8'], $free->pluck('number')->all());
    }

    public function test_r2_booking_a_free_room_is_accepted_with_an_id(): void
    {
        $result = $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));

        $this->assertTrue($result->isAccepted());
        $this->assertSame('Accepted R101', (string) $result);
    }

    public function test_r3_a_clash_is_unavailable_and_saves_nothing(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));

        $result = $this->service->reserve($this->omar, $this->r7, $this->nov(13, 15));

        $this->assertSame('Unavailable', (string) $result);
        $this->assertSame(1, Reservation::count());
    }

    public function test_r3_check_out_day_is_free_for_the_next_guest(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));

        $result = $this->service->reserve($this->nora, $this->r7, $this->nov(14, 16));

        $this->assertSame('Accepted R102', (string) $result);
    }

    public function test_r3_invalid_dates_are_refused_and_save_nothing(): void
    {
        $result = $this->service->reserve($this->omar, $this->r8, $this->nov(15, 15));

        $this->assertSame('InvalidDates', (string) $result);
        $this->assertSame(0, Reservation::count());
    }

    public function test_r3_r8_examples(): void
    {
        $this->service->reserve($this->maya, $this->r8, $this->nov(20, 22));

        $this->assertSame('Accepted R102', (string) $this->service->reserve($this->omar, $this->r8, $this->nov(22, 24)));
        $this->assertSame('Unavailable', (string) $this->service->reserve($this->nora, $this->r8, $this->nov(21, 23)));
    }

    public function test_r4_cancel_frees_the_room_and_keeps_the_history(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));

        $this->assertTrue($this->service->cancel('R101'));
        $this->assertSame(['R7', 'R8'], $this->service->findFreeRooms($this->nov(12, 14))->pluck('number')->all());
        $this->assertSame(ReservationStatus::Cancelled, $this->store->find('R101')->status);
        $this->assertSame(1, Reservation::count()); // nothing is deleted
    }

    public function test_r4_cancelling_twice_or_an_unknown_id_returns_false(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));
        $this->service->cancel('R101');

        $this->assertFalse($this->service->cancel('R101'));
        $this->assertFalse($this->service->cancel('R999'));
        $this->assertFalse($this->service->cancel('nonsense'));
    }

    public function test_r5_a_reservation_can_be_viewed_by_its_id(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));

        $reservation = $this->store->find('R101');

        $this->assertSame('Maya', $reservation->guest->name);
        $this->assertSame('R7', $reservation->room->number);
        $this->assertSame('2026-11-12', $reservation->stay()->checkIn->toDateString());
        $this->assertSame('2026-11-14', $reservation->stay()->checkOut->toDateString());
        $this->assertSame(ReservationStatus::Confirmed, $reservation->status);
        $this->assertNull($this->store->find('R999'));
    }

    public function test_confirmation_emails_are_sent_only_for_accepted_bookings(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));
        $this->service->reserve($this->omar, $this->r7, $this->nov(13, 15));
        $this->service->reserve($this->nora, $this->r7, $this->nov(14, 16));
        $this->service->reserve($this->omar, $this->r8, $this->nov(15, 15));

        $this->assertSame(2, $this->email->sent());
    }

    /**
     * The BUG, kept on purpose (P09 step 1). Two Fibers share one connection, so this only proves the
     * check-then-save gap of version 1: with no strategy and no constraint, both requests are accepted.
     * It does NOT test the repairs: those need two real connections (ConcurrentBookingTest).
     */
    public function test_race_without_any_protection_double_books_the_room(): void
    {
        NoDoubleBookingConstraint::drop();

        try {
            $this->runFiberRace(ConcurrencyStrategy::Unprotected);

            $this->assertSame(2, $this->store->countConfirmed($this->r7, $this->nov(12, 14)));
        } finally {
            Reservation::truncate();
            NoDoubleBookingConstraint::add();
        }
    }

    /**
     * The last line of defence: even the unprotected code cannot double-book while the constraint exists.
     * ADR-003: the refusal (23P01) reaches the guest as Unavailable, not as a database error.
     */
    public function test_the_database_constraint_refuses_the_second_confirmed_booking(): void
    {
        $this->assertTrue(NoDoubleBookingConstraint::exists());

        $answers = $this->runFiberRace(ConcurrencyStrategy::Unprotected);

        $this->assertSame(['Maya' => 'Accepted R101', 'Omar' => 'Unavailable'], $answers);
        $this->assertSame(1, $this->store->countConfirmed($this->r7, $this->nov(12, 14)));
    }

    public function test_the_constraint_allows_the_check_out_day_and_cancelled_bookings(): void
    {
        $this->service->reserve($this->maya, $this->r7, $this->nov(12, 14));
        $this->service->reserve($this->nora, $this->r7, $this->nov(14, 16)); // shares no night: allowed

        $this->service->cancel('R101');
        $this->assertSame('Accepted R103', (string) $this->service->reserve($this->omar, $this->r7, $this->nov(12, 14)));
    }

    /** @return array{Maya?: string, Omar?: string} the two answers */
    private function runFiberRace(ConcurrencyStrategy $strategy): array
    {
        $service = $this->app->makeWith(BookingService::class, [
            'notifications' => $this->email,
            'pause' => new FiberPause(50),
            'strategy' => $strategy,
        ]);
        $stay = $this->nov(12, 14);

        $answers = [];
        $scheduler = new FiberScheduler();
        $scheduler->spawn(0, function () use (&$answers, $service, $stay): void {
            $answers['Maya'] = (string) $service->reserve($this->maya, $this->r7, $stay);
        });
        $scheduler->spawn(10, function () use (&$answers, $service, $stay): void {
            $answers['Omar'] = (string) $service->reserve($this->omar, $this->r7, $stay);
        });
        $scheduler->run();

        return $answers;
    }

    private function nov(int $checkIn, int $checkOut): DateRange
    {
        return new DateRange(sprintf('2026-11-%02d', $checkIn), sprintf('2026-11-%02d', $checkOut));
    }
}
FILE_EOF
echo "Wrote tests/Feature/BookingServiceTest.php"

cat > tests/Feature/ConcurrentBookingTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Console\RaceRunner;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\Internal\NoDoubleBookingConstraint;
use App\Hotel\Reservations\Reservation;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use PHPUnit\Framework\Attributes\DataProvider;
use Tests\TestCase;

/**
 * REAL concurrency: each pair is two separate PHP processes with two PostgreSQL connections, released
 * at the same moment, with a 100 ms gap between the check and the save. Needs PostgreSQL (see phpunit.xml).
 * (Fibers share one connection and cannot test locks.)
 */
final class ConcurrentBookingTest extends TestCase
{
    use DatabaseTruncation;

    private const PAIRS = 5;

    private const PAUSE_MS = 100;

    /** Without the constraint, only the strategy stands between the two guests. */
    #[DataProvider('strategiesThatMustProtectOnTheirOwn')]
    public function test_the_strategy_alone_never_double_books(ConcurrencyStrategy $strategy): void
    {
        $results = $this->raceWithoutConstraint($strategy);

        foreach ($results as $pair) {
            $this->assertSame(1, $pair['confirmed'], "pair {$pair['pair']}: " . implode(' | ', $pair['answers']));
            $this->assertSame(1, $pair['accepted'], "pair {$pair['pair']}: " . implode(' | ', $pair['answers']));
            $this->assertContains('Unavailable', $pair['answers'], "the loser must hear Unavailable, pair {$pair['pair']}");
        }
    }

    public static function strategiesThatMustProtectOnTheirOwn(): array
    {
        return [
            'optimistic version check' => [ConcurrencyStrategy::Optimistic],
            'short row-lock transaction' => [ConcurrencyStrategy::RowLock],
        ];
    }

    /** The atomic insert is only complete together with the constraint: that is the realistic set-up. */
    public function test_atomic_insert_with_the_constraint_never_double_books(): void
    {
        $this->assertTrue(NoDoubleBookingConstraint::exists());

        foreach ($this->race(ConcurrencyStrategy::AtomicInsert) as $pair) {
            $this->assertSame(1, $pair['confirmed'], "pair {$pair['pair']}: " . implode(' | ', $pair['answers']));
            $this->assertSame(1, $pair['accepted'], "pair {$pair['pair']}: " . implode(' | ', $pair['answers']));
        }
    }

    /** The same race on the version 1 code, no constraint: the double booking really happens. */
    public function test_without_protection_the_same_race_double_books(): void
    {
        $results = $this->raceWithoutConstraint(ConcurrencyStrategy::Unprotected);

        $doubles = count(array_filter($results, static fn (array $r): bool => $r['confirmed'] > 1));

        $this->assertGreaterThan(0, $doubles, 'The race should double-book at least once in ' . self::PAIRS . ' pairs.');
    }

    /**
     * With the constraint, even the version 1 code cannot leave two bookings: the database stops the second.
     * ADR-003: the second guest gets a clean answer, Unavailable (23P01) or TooMuchContention (40P01, try again),
     * never a database error.
     */
    public function test_the_constraint_alone_stops_the_unprotected_code(): void
    {
        foreach ($this->race(ConcurrencyStrategy::Unprotected) as $pair) {
            $shown = "pair {$pair['pair']}: " . implode(' | ', $pair['answers']);
            $this->assertSame(1, $pair['confirmed'], $shown);
            $this->assertSame(1, $pair['accepted'], $shown);

            $unclean = array_filter(
                $pair['answers'],
                static fn (string $a): bool => ! str_starts_with($a, 'Accepted') && ! in_array($a, ['Unavailable', 'TooMuchContention'], true),
            );
            $this->assertSame([], array_values($unclean), $shown);
        }
    }

    /** @return list<array{pair: int, answers: list<string>, accepted: int, confirmed: int}> */
    private function raceWithoutConstraint(ConcurrencyStrategy $strategy): array
    {
        NoDoubleBookingConstraint::drop();

        try {
            return $this->race($strategy);
        } finally {
            Reservation::truncate(); // the race left double bookings: the constraint cannot be added while they exist
            NoDoubleBookingConstraint::add();
        }
    }

    /** @return list<array{pair: int, answers: list<string>, accepted: int, confirmed: int}> */
    private function race(ConcurrencyStrategy $strategy): array
    {
        return (new RaceRunner())->run($strategy, self::PAIRS, self::PAUSE_MS, [
            'APP_ENV' => 'testing',
            'DB_CONNECTION' => 'pgsql',
            'DB_DATABASE' => (string) config('database.connections.pgsql.database'),
            'CACHE_STORE' => 'array',
            'SESSION_DRIVER' => 'array',
            'QUEUE_CONNECTION' => 'sync',
        ]);
    }
}
FILE_EOF
echo "Wrote tests/Feature/ConcurrentBookingTest.php"

cat > docker-compose.yml <<'FILE_EOF'
# The hotel booking app's database and cache. Start: docker compose up -d   Stop: docker compose down
# Host ports: PostgreSQL 5433 (never clashes with a PostgreSQL already installed on your Mac, 5432),
# Redis 6379. Change them with HOTEL_DB_PORT / HOTEL_REDIS_PORT.
# The matching .env lines are in .env.example (DB_PORT=5433, DB_DATABASE=hotel, CACHE_STORE=redis).
services:
  db:
    image: postgres:18
    environment:
      POSTGRES_DB: hotel
      POSTGRES_USER: hotel
      POSTGRES_PASSWORD: hotel       # for your laptop only
    ports:
      - "${HOTEL_DB_PORT:-5433}:5432"
    volumes:
      - hotel-data:/var/lib/postgresql   # the data survives a restart

  cache:
    image: redis:8
    ports:
      - "${HOTEL_REDIS_PORT:-6379}:6379"
    # No volume on purpose: the cache only holds copies. PostgreSQL is the source of truth (ADR-002).

volumes:
  hotel-data:
FILE_EOF
echo "Wrote docker-compose.yml"

cat > .env.example <<'FILE_EOF'
APP_NAME=Laravel
APP_ENV=local
APP_KEY=
APP_DEBUG=true
APP_URL=http://localhost:5080

APP_LOCALE=en
APP_FALLBACK_LOCALE=en
APP_FAKER_LOCALE=en_US

APP_MAINTENANCE_DRIVER=file
# APP_MAINTENANCE_STORE=database

# PHP_CLI_SERVER_WORKERS=4

BCRYPT_ROUNDS=12

LOG_CHANNEL=stack
LOG_STACK=single
LOG_DEPRECATIONS_CHANNEL=null
LOG_LEVEL=debug

# PostgreSQL. With Docker (docker compose up -d) these values work as they are.
# With a PostgreSQL installed on your computer instead: DB_PORT=5432 and your own user, password and database.
DB_CONNECTION=pgsql
DB_HOST=127.0.0.1
DB_PORT=5433
DB_DATABASE=hotel
DB_USERNAME=hotel
DB_PASSWORD=hotel

SESSION_DRIVER=database
SESSION_LIFETIME=120
SESSION_ENCRYPT=false
SESSION_PATH=/
SESSION_DOMAIN=null

BROADCAST_CONNECTION=log
FILESYSTEM_DISK=local
QUEUE_CONNECTION=database

# P08: the search cache and the GET /stats counters. Redis comes with docker compose (service "cache").
# Without Redis: CACHE_STORE=file (works, but it is not what the activity sheet measures).
CACHE_STORE=redis
# CACHE_PREFIX=

MEMCACHED_HOST=127.0.0.1

REDIS_CLIENT=predis   # the PHP package from composer.json; no PHP extension needed
REDIS_HOST=127.0.0.1
REDIS_PASSWORD=null
REDIS_PORT=6379

MAIL_MAILER=log
MAIL_SCHEME=null
MAIL_HOST=127.0.0.1
MAIL_PORT=2525
MAIL_USERNAME=null
MAIL_PASSWORD=null
MAIL_FROM_ADDRESS="hello@example.com"
MAIL_FROM_NAME="${APP_NAME}"

AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
AWS_DEFAULT_REGION=us-east-1
AWS_BUCKET=
AWS_USE_PATH_STYLE_ENDPOINT=false

VITE_APP_NAME="${APP_NAME}"

# Hotel booking app (config/hotel.php)
HOTEL_CACHE=true            # P08: false switches the search cache off, to measure without it
HOTEL_CONCURRENCY=lock      # P09: unprotected | atomic | optimistic | lock
HOTEL_SLOW_STEP=0           # P09: seconds between the check and the save; 1 makes the race happen every time
FILE_EOF
echo "Wrote .env.example"

cat > tests/Feature/RefusedSaveTest.php <<'FILE_EOF'
<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Reservations\ReservationStore;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\Pause;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

/**
 * P09 / ADR-003: when the database refuses the save, every strategy answers Unavailable, never a 500.
 * To reach the constraint, the "slow step" itself slips a clashing booking in between the check and
 * the save, so the pre-check said "free" and only PostgreSQL can stop the second row.
 */
final class RefusedSaveTest extends TestCase
{
    use DatabaseTruncation;

    public function test_unprotected_maps_the_refusal_to_unavailable(): void
    {
        $this->assertRefusalBecomesUnavailable(ConcurrencyStrategy::Unprotected);
    }

    public function test_optimistic_maps_the_refusal_to_unavailable(): void
    {
        $this->assertRefusalBecomesUnavailable(ConcurrencyStrategy::Optimistic);
    }

    public function test_row_lock_maps_the_refusal_to_unavailable(): void
    {
        $this->assertRefusalBecomesUnavailable(ConcurrencyStrategy::RowLock);
    }

    public function test_a_busy_room_answers_503_with_retry_after(): void
    {
        Room::create(['number' => 'R7', 'type' => 'Standard']);
        $busy = new class extends \RuntimeException implements Pause {
            public function wait(): void
            {
                throw new TooMuchContention('busy');
            }
        };
        $this->app->instance(Pause::class, $busy);
        $this->app->instance(ConcurrencyStrategy::class, ConcurrencyStrategy::RowLock);

        $this->postJson('/reservations', [
            'guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7',
            'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14',
        ])
            ->assertStatus(503)
            ->assertHeader('Retry-After', '1')
            ->assertExactJson([
                'title' => 'Busy',
                'status' => 503,
                'detail' => 'Too many bookings for this room at the same moment. Nothing was saved; try again.',
            ]);

        $this->assertSame(0, Reservation::query()->count());
    }

    private function assertRefusalBecomesUnavailable(ConcurrencyStrategy $strategy): void
    {
        $room = Room::create(['number' => 'R7', 'type' => 'Standard']);
        $maya = Guest::create(['name' => 'Maya', 'email' => 'maya@example.com']);
        $omar = Guest::create(['name' => 'Omar', 'email' => 'omar@example.com']);
        $stay = new DateRange('2026-11-12', '2026-11-14');

        // Maya's booking arrives during Omar's slow step: after his check, before his save.
        $mayaSlipsIn = new class ($maya, $room, $stay) implements Pause {
            public function __construct(private Guest $guest, private Room $room, private DateRange $stay)
            {
            }

            public function wait(): void
            {
                DB::table('reservations')->insert([
                    'guest_id' => $this->guest->getKey(),
                    'room_id' => $this->room->getKey(),
                    'check_in' => $this->stay->checkIn->toDateString(),
                    'check_out' => $this->stay->checkOut->toDateString(),
                    'status' => 'Confirmed',
                    'created_at' => now(),
                    'updated_at' => now(),
                ]);
            }
        };

        $service = $this->app->makeWith(BookingService::class, [
            'notifications' => new EmailNotificationSender(),
            'pause' => $mayaSlipsIn,
            'strategy' => $strategy,
        ]);

        $result = $service->reserve($omar, $room, $stay);

        $this->assertSame('Unavailable', (string) $result, $strategy->value . ' must answer Unavailable, not throw');
        $this->assertLessThanOrEqual(1, $this->app->make(ReservationStore::class)->countConfirmed($room, $stay));
        $this->assertSame(0, Reservation::query()->where('guest_id', $omar->getKey())->count(), 'Omar must not be saved');
    }
}
FILE_EOF
echo "Wrote tests/Feature/RefusedSaveTest.php"

cat > tools/api-check.sh <<'FILE_EOF'
#!/usr/bin/env bash
# P07 Step 8: the requests of docs/api-check.md, run for you, with the restart check.
# It starts its own copy of the app, compares every answer with the expected one EXACTLY,
# stops the app, starts it again, and checks that the booking is still there.
# Then it writes ✓ / ✗ into docs/api-check.md and the result into docs/design-notes.md.
#
# Usage, from the project folder, with PostgreSQL (and Redis, if CACHE_STORE=redis) running:
#   bash tools/api-check.sh          # asks first: it empties the database (migrate:fresh --seed)
#   bash tools/api-check.sh --yes    # no question
# Stop your own `php artisan serve` first: the tool needs the port (PORT=5080 by default).

set -uo pipefail

PORT="${PORT:-5080}"
U="http://127.0.0.1:$PORT"
DOC=docs/api-check.md
NOTES=docs/design-notes.md
LOG="${TMPDIR:-/tmp}/hotel-api-check-serve.log"
SERVER_PID=""

if [ ! -f artisan ] || [ ! -f "$DOC" ]; then
  echo "Run this from the project folder (the one that contains 'artisan' and $DOC)."
  exit 2
fi

if curl -s -o /dev/null --max-time 2 "$U/stats"; then
  echo "Something already answers on port $PORT. Stop your 'php artisan serve' first (Ctrl+C), or run with PORT=5090."
  exit 2
fi

if [ "${1:-}" != "--yes" ]; then
  printf 'This empties the database in your .env (php artisan migrate:fresh --seed). Continue? [y/N] '
  read -r answer
  case "$answer" in y|Y|yes) ;; *) echo "Nothing was changed."; exit 1 ;; esac
fi

start_app() {
  php artisan serve --host=127.0.0.1 --port="$PORT" > "$LOG" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 50); do
    curl -s -o /dev/null --max-time 1 "$U/stats" && return 0
    sleep 0.2
  done
  echo "The app did not start on $U. Its log:"; cat "$LOG"
  stop_app
  exit 2
}

stop_app() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  pkill -f -- "-S 127.0.0.1:$PORT" 2>/dev/null   # the PHP web server that 'artisan serve' started
  SERVER_PID=""
  for _ in $(seq 1 25); do
    curl -s -o /dev/null --max-time 1 "$U/stats" || return 0
    sleep 0.2
  done
}

trap stop_app EXIT

echo "Resetting the database ..."
php artisan migrate:fresh --seed --force > /dev/null || { echo "migrate:fresh failed: is PostgreSQL running? Check DB_* in .env."; exit 2; }
php artisan cache:clear > /dev/null || { echo "cache:clear failed: is Redis running? (or set CACHE_STORE=file in .env)"; exit 2; }

MARK=()   # plain array: macOS still ships bash 3.2
PASS=0
FAIL=0
BODY=""
CODE=""

req() { # req METHOD PATH [BODY_FILE]
  local out
  if [ -n "${3:-}" ]; then
    out=$(curl -s -w $'\n%{http_code}' -X "$1" -H "Content-Type: application/json" --data "@$3" "$U$2")
  else
    out=$(curl -s -w $'\n%{http_code}' -X "$1" "$U$2")
  fi
  CODE="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
  [ "$BODY" = "$CODE" ] && BODY=""
}

check() { # check N WANT_CODE WANT_BODY
  if [ "$CODE" = "$2" ] && [ "$BODY" = "$3" ]; then
    MARK[$1]="✓"; PASS=$((PASS + 1)); echo "✓ $1  $CODE $BODY"
  else
    MARK[$1]="✗"; FAIL=$((FAIL + 1)); echo "✗ $1  got $CODE $BODY"; echo "     want $2 $3"
  fi
}

SEARCH="/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
BOTH='{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}],"next":null}'
ONLY_R8='{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R8","type":"Deluxe"}],"next":null}'

start_app
echo "App started on $U"
echo

req GET "$SEARCH";                                          check 1 200 "$BOTH"
req POST /reservations docs/requests/maya-r7.json;          check 2 201 '{"id":"R101","status":"Confirmed","notificationFailed":false}'
req POST /reservations docs/requests/omar-r7.json;          check 3 409 '{"title":"Unavailable","status":409,"detail":"The room is booked for at least one night of this stay."}'
req POST /reservations docs/requests/omar-r8.json;          check 4 400 '{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}'
req GET "$SEARCH";                                          check 5 200 "$ONLY_R8"
req DELETE /reservations/R101;                              check 6 204 ''
req DELETE /reservations/R101;                              check 7 404 '{"title":"NotFound","status":404,"detail":"There is no confirmed reservation R101."}'
req POST /reservations docs/requests/maya-r7.json;          check 8 201 '{"id":"R102","status":"Confirmed","notificationFailed":false}'

echo
echo "Restart: stopping the app ..."
stop_app
if curl -s -o /dev/null --max-time 1 "$U/stats"; then
  echo "The app did not stop."; MARK[9]="✗"; FAIL=$((FAIL + 1))
else
  start_app
  MARK[9]="✓"; PASS=$((PASS + 1)); echo "✓ 9  stopped and started again, the app listens on $U"
fi
req GET "$SEARCH";                                          check 10 200 "$ONLY_R8"

ROWS=$(php -r '
require "vendor/autoload.php";
$app = require "bootstrap/app.php";
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
foreach (Illuminate\Support\Facades\DB::table("reservations")->orderBy("id")->get() as $r) {
    echo "R" . (100 + $r->id) . " room_id=" . $r->room_id . " " . $r->check_in . " to " . $r->check_out . " " . $r->status . "\n";
}')
echo
echo "Rows in the reservations table:"
echo "$ROWS"
WANT_ROWS=$'R101 room_id=1 2026-11-12 to 2026-11-14 Cancelled\nR102 room_id=1 2026-11-12 to 2026-11-14 Confirmed'
if [ "$ROWS" = "$WANT_ROWS" ]; then DB_OK="✓"; PASS=$((PASS + 1)); else DB_OK="✗"; FAIL=$((FAIL + 1)); fi
echo "$DB_OK the two rows (R101 Cancelled, R102 Confirmed)"

# ---- write the marks into docs/api-check.md ----
MARKS=""
for n in 1 2 3 4 5 6 7 8 9 10; do MARKS="$MARKS$n=${MARK[$n]:-✗};"; done
WHEN=$(date '+%Y-%m-%d %H:%M')
MARKS="$MARKS" perl -i -pe '
  BEGIN { for my $pair (split /;/, $ENV{MARKS}) { my ($k, $v) = split /=/, $pair, 2; $m{$k} = $v; } }
  if (/^\| (\d+) \|/ && exists $m{$1}) { my $mark = $m{$1}; s/\|[^|]*\|\s*$/| $mark |\n/ }
' "$DOC"

RESULT_BLOCK="## Last run (tools/api-check.sh)

$WHEN, against the database in .env (CACHE_STORE=$(php -r 'require "vendor/autoload.php"; $a = require "bootstrap/app.php"; $a->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap(); echo config("cache.default");')): $PASS passed, $FAIL failed.

\`\`\`text
$ROWS
\`\`\`
"
# keep exactly one "Last run" block, at the end of the file
RESULT_BLOCK="$RESULT_BLOCK" perl -0 -i -pe 's/\n+## Last run \(tools\/api-check\.sh\)\n.*\z//s; s/\n*\z/\n\n$ENV{RESULT_BLOCK}/' "$DOC"
echo
echo "Wrote the marks into $DOC"

if [ "$FAIL" = 0 ] && [ -f "$NOTES" ]; then
  LINE="- Restart check: R102 booked, app stopped and started again, the search still shows only R8; the table holds R101 Cancelled and R102 Confirmed (tools/api-check.sh, $WHEN)."
  if grep -q "Restart check (step 8 of docs/api-check.md): TODO" "$NOTES"; then
    LINE="$LINE" perl -i -pe 's/^- Restart check \(step 8 of docs\/api-check\.md\): TODO.*$/$ENV{LINE}/' "$NOTES"
    echo "Filled the restart check in $NOTES"
  fi
fi

echo
echo "Done: $PASS passed, $FAIL failed."
[ "$FAIL" = 0 ]
FILE_EOF
echo "Wrote tools/api-check.sh"

chmod +x tools/api-check.sh

# replace FILE OLD NEW: exact text, once; says so if the text is not found
replace() {
  local file="$1"
  [ -f "$file" ] || { echo "  skip $file (missing)"; return 0; }
  if OLD="$2" perl -0 -e 'local $/; my $s = <STDIN>; exit(index($s, $ENV{OLD}) >= 0 ? 0 : 1)' < "$file"; then
    OLD="$2" NEW="$3" perl -0pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/' "$file"
    echo "  updated $file"
  else
    echo "  $file: text not found (already updated, or fix-2 not applied), unchanged"
  fi
}

# hotel:race (from fix-2) counted "stopped by the database"; the loser now gets Unavailable or Busy.
replace app/Console/Commands/HotelRace.php \
  "\$refused = count(array_filter(\$results, static fn (array \$r): bool => array_intersect(['RefusedByDatabase', 'DeadlockVictim'], \$r['answers']) !== []));" \
  "\$busy = count(array_filter(\$results, static fn (array \$r): bool => in_array('TooMuchContention', \$r['answers'], true)));"
replace app/Console/Commands/HotelRace.php \
  "other=%d  (second guest stopped by the database: %d)'," \
  "other=%d  (second guest answered Busy, try again: %d)',"
replace app/Console/Commands/HotelRace.php \
  "\$strategy->value, \$pairs, \$oneWinner, \$double, \$other, \$refused," \
  "\$strategy->value, \$pairs, \$oneWinner, \$double, \$other, \$busy,"

replace docs/adr-003-booking-concurrency.md \
  "  - Only the \`atomic\` strategy turns a 23P01 refusal into \`Unavailable\`. In the
    \`lock\` and \`optimistic\` paths a refusal, a \`TooMuchContention\` or a
    \`lock_timeout\` would reach the guest as a 500." \
  "  - (Fixed after P09) Every strategy now turns a 23P01 refusal into
    \`Unavailable\` (409). A \`lock_timeout\` (55P03), a deadlock (40P01) or an
    optimistic \`TooMuchContention\` answers \`503 Busy\` with \`Retry-After: 1\`;
    nothing was saved, so the guest may simply try again
    (tests/Feature/RefusedSaveTest.php)."

replace docs/p09-protect-the-last-seat.md \
  "Known gap: \`TooMuchContention\` is not mapped to HTTP yet (it would be a 500; a 503 + \`Retry-After\` is the natural next step, with an \`openapi.yaml\` entry)." \
  "Fixed after P09: \`TooMuchContention\` (and a lock timeout or deadlock) answers \`503 Busy\` with \`Retry-After: 1\`, and every strategy maps the constraint's refusal (23P01) to \`Unavailable\` (docs/openapi.yaml 1.2.0, tests/Feature/RefusedSaveTest.php)."

replace docs/interleaving.md \
  "The app must treat the refusal (SQLSTATE 23P01) as Unavailable: the atomic strategy does, the unprotected demo code does not catch it, so the database error reaches the caller." \
  "The app must treat the refusal (SQLSTATE 23P01) as Unavailable. At first only the atomic strategy did; after P09 every strategy does (ADR-003)."

replace docs/api-check.md \
  "Write ✓ in the last column when your answer is exactly the expected one. The ✓ marks are yours to fill in
after you have run the requests; they are empty on purpose." \
  "Write ✓ in the last column when your answer is exactly the expected one. Or run \`bash tools/api-check.sh\`:
it runs all ten requests (with the restart), compares them exactly and writes the marks itself."

replace docs/api-check.md \
  "Then look inside the database (use the user and database name from your \`.env\`; here \`postgres\` and \`hotel_booking\`):" \
  "Then look inside the database (with Docker: \`docker compose exec db psql -U hotel -d hotel -c \"...\"\`; with a local
PostgreSQL use the user and database name from your \`.env\`, for example \`postgres\` and \`hotel_booking\`):"

if [ -f docs/design-notes.md ] && ! grep -q "## Fixes 3-4-5 after P09" docs/design-notes.md; then
  cat >> docs/design-notes.md <<'EOF'

## Fixes 3-4-5 after P09
- Every strategy maps the constraint's refusal (23P01) to Unavailable (409). Lock timeout (55P03), deadlock (40P01)
  and an optimistic TooMuchContention answer 503 Busy with Retry-After: 1 (openapi.yaml 1.2.0). Never a 500.
- Tests: 4 more (tests/Feature/RefusedSaveTest.php). Two old tests now expect the clean answer instead of a database error.
- docker-compose.yml: Redis 8 next to PostgreSQL (service cache, P08 Step 2). .env.example matches docker compose
  (pgsql on 5433, CACHE_STORE=redis, REDIS_CLIENT=predis).
- tools/api-check.sh runs the ten requests of docs/api-check.md, restart included, and writes the ✓ marks.
EOF
  echo "  updated docs/design-notes.md"
fi

echo
echo "Done with fixes 3 and 4. Check:  php artisan test   (4 tests more than before)"
echo
echo "Fix 5 needs the database running (docker compose up -d, or your local PostgreSQL) and NO"
echo "'php artisan serve' on port 5080. It EMPTIES the database in your .env."
printf 'Run tools/api-check.sh now? [y/N] '
read -r answer || answer=""
case "$answer" in
  y|Y|yes) bash tools/api-check.sh --yes ;;
  *) echo "Later: bash tools/api-check.sh" ;;
esac
