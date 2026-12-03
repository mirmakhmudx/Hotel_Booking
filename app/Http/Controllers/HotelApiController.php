<?php

declare(strict_types=1);

namespace App\Http\Controllers;

use App\Api\AvailabilityCache;
use App\Api\Commit\Outcome;
use App\Api\Commit\PostgresParticipant;
use App\Api\Commit\TwoPhaseCommit;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Reservations\BookingOutcome;
use App\Hotel\Reservations\BookingResult;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\IdempotencyStore;
use App\Hotel\Reservations\RequestHash;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Http\Problem;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Database\Eloquent\Collection;
use Symfony\Component\HttpFoundation\Response;
use Illuminate\Support\Facades\DB;
use Throwable;

final class HotelApiController extends Controller
{
    private const FIELDS = ['guestName', 'guestEmail', 'room', 'checkIn', 'checkOut'];

    private const BODY_DETAIL = 'The body must be JSON with guestName, guestEmail, room, checkIn and checkOut.';

    private const DATE_DETAIL = 'checkIn and checkOut must be dates such as 2026-11-12.';

    private const STAY_DETAIL = 'checkOut must be after checkIn.';

    private const BUSY_DETAIL = 'Too many bookings for this room at the same moment. Nothing was saved; try again.';

    private const REUSED_DETAIL = 'This key was used for a different request.';

    public function __construct(
        private readonly BookingService $booking,
        private readonly RoomCatalog $rooms,
        private readonly Stats $stats,
        private readonly AvailabilityCache $cache,
        private readonly CountingNotificationSender $notifications,
        private readonly IdempotencyStore $keys,
        private readonly Reads $reads,
        private readonly ReadYourWrites $ownWrites,
        private readonly TwoPhaseCommit $coordinator,
    ) {
    }

    /** P08: the four search counters. P10: and the notification queue's four counters next to them. */
    public function stats(): JsonResponse
    {
        return response()->json($this->stats->asArray() + $this->notifications->counts()->asArray());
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
        $read = null; // P12: which database answered; none when Redis did

        if ($free !== null) {
            $this->stats->add('cacheHits');
        } else {
            // P12: a miss reads the replica - or the primary, for a guest who has just written.
            $read = $this->reads->run($this->ownWrites->choose($request), fn (BookingService $service): Collection => $service->findFreeRooms($stay));
            $free = $read->result;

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

        $answer = response()->json([
            'checkIn' => $request->query('checkIn'),
            'checkOut' => $request->query('checkOut'),
            'rooms' => $page->map(fn (Room $room): array => ['number' => $room->number, 'type' => $room->type])->all(),
            'next' => $rest->count() > $page->count() ? $page->last()->number : null,
        ]);

        return $read === null ? $answer : $read->label($answer);
    }

    /**
     * P12: one reservation - the guest's booking page. It reads the replica, except for a guest who
     * has just written: she reads the primary, which certainly has her booking.
     */
    public function show(Request $request, string $id): Response
    {
        $read = $this->reads->run($this->ownWrites->choose($request), function (BookingService $service) use ($id): JsonResponse {
            $found = $service->findReservation($id);

            if ($found === null) {
                return Problem::response(404, 'NotFound', 'There is no reservation ' . $id . '.');
            }

            return response()->json([
                'id' => $found->code,
                'room' => $found->room->number,
                'checkIn' => $found->check_in->toDateString(),
                'checkOut' => $found->check_out->toDateString(),
                'status' => $found->status->value,
            ]);
        });

        return $read->label($read->result);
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
        $stay = new DateRange($checkIn, $checkOut);

        // P11: a request with an Idempotency-Key claims it first; one without books as P10 did. has(), not
        // header(): an empty header is still a key. P12b: either way the booking and its deposit are
        // written in open transactions in two databases, and the unit of work commits both or neither.
        $answer = $this->inUnitOfWork(fn (): JsonResponse => $request->headers->has('Idempotency-Key')
            ? $this->reserveOnce(
                (string) $request->headers->get('Idempotency-Key'),
                RequestHash::of($body['guestName'], $body['guestEmail'], $body['room'], $body['checkIn'], $body['checkOut']),
                $guest,
                $room,
                $stay,
            )
            : $this->reserveNow($guest, $room, $stay));

        if ($answer->getStatusCode() === 201) {
            $this->cache->invalidate(); // after the booking is committed in PostgreSQL
            $this->ownWrites->remember($answer); // P12: her next reads go to the primary for a while
        }

        return $answer;
    }

    /** P10's booking path, unchanged. */
    private function reserveNow(Guest $guest, Room $room, DateRange $stay): JsonResponse
    {
        try {
            return $this->toHttp($this->booking->reserve($guest, $room, $stay));
        } catch (TooMuchContention) {
            // P09: the room was too busy to decide (lock_timeout, deadlock, or every optimistic attempt lost).
            // Nothing was saved, so the guest may simply try again.
            return Problem::response(503, 'Busy', self::BUSY_DETAIL)->header('Retry-After', '1');
        }
    }

    /**
     * P11 Steps 3-5: claim the key, then book, then write the reservation next to the key - all inside
     * the transaction inOneTransaction() opened, so the key and the booking become real together.
     */
    private function reserveOnce(string $key, string $hash, Guest $guest, Room $room, DateRange $stay): JsonResponse
    {
        // 1. Claim the key. The database decides who was first: a second request with the same key
        //    waits here for the first one's COMMIT, then finds the key taken.
        $claim = $this->keys->claim($key, $hash);

        if (! $claim->claimed) {
            // 2. Seen before. The same request again, or the same key on a different one?
            if ($claim->storedHash !== $hash) {
                return Problem::response(422, 'IdempotencyKeyReused', self::REUSED_DETAIL);
            }

            // The work is not repeated; the answer is. Built the same way as the first time, so the body
            // is the same byte for byte. notificationFailed is false: the booking is long saved.
            return $this->toHttp(BookingResult::accepted((string) $claim->storedReservationCode));
        }

        // 3. A new key: book exactly as P10 does.
        $answer = $this->reserveNow($guest, $room, $stay);

        if ($answer->getStatusCode() === 201) {
            $this->keys->complete($key, (string) $answer->getData(true)['id']); // 4. the key now answers for R101
        } else {
            $this->keys->release($key); // refused or busy: a later attempt must be free to try again
        }

        return $answer;
    }

    /**
     * The unit of work for a keyed booking: one transaction for the key and the booking. The answer
     * decides: a 2xx commits, anything else rolls back - so a refused booking leaves no key behind, and a
     * crash midway leaves neither the key nor the booking.
     *
     * @param  callable(): JsonResponse  $work
     */
    /**
     * One booking request, as one unit of work (P11, then P12b).
     *
     * The hotel transaction is opened here; the payments transaction is opened by the payment service
     * on the first deposit, so a request that took none never touches the payments database.
     *   - not 2xx                 roll back both: a refused booking leaves no key, no row, no money taken
     *   - 2xx, no deposit         commit the hotel database alone (a retry answered from its key)
     *   - 2xx with a deposit      two databases changed: two-phase commit, named after the reservation
     */
    private function inUnitOfWork(callable $work): JsonResponse
    {
        $hotel = DB::connection();
        $payments = DB::connection('payments'); // only an object: it connects when a deposit is taken
        $hotel->beginTransaction();

        try {
            $answer = $work();
        } catch (Throwable $failure) {
            $this->rollBackBoth($hotel, $payments);

            throw $failure;
        }

        if (! $answer->isSuccessful()) {
            $this->rollBackBoth($hotel, $payments);

            return $answer;
        }

        if ($payments->transactionLevel() === 0) {
            $hotel->commit();

            return $answer;
        }

        // P12b: two databases changed. They commit together, or neither does.
        try {
            $outcome = $this->coordinator->commit((string) $answer->getData(true)['id'], [
                new PostgresParticipant('booking', $hotel, DB::connection('hotel_commits')),
                new PostgresParticipant('payment', $payments, DB::connection('payments_commits')),
            ]);
        } finally {
            $this->rollBackBoth($hotel, $payments); // a participant never asked still has its transaction open
        }

        return $outcome === Outcome::Committed
            ? $answer
            : Problem::response(503, 'NotBooked', 'The two databases could not both promise to commit, so nothing was booked.');
    }

    private function rollBackBoth(\Illuminate\Database\Connection $hotel, \Illuminate\Database\Connection $payments): void
    {
        if ($hotel->transactionLevel() > 0) {
            $hotel->rollBack(0);
        }

        if ($payments->transactionLevel() > 0) {
            try {
                $payments->rollBack(0);
            } catch (Throwable) {
                DB::purge('payments'); // the payments database is gone: its session ends, and so does its transaction
            }
        }
    }

    public function cancel(string $id): Response
    {
        if (! $this->booking->cancel($id)) {
            return Problem::response(404, 'NotFound', 'There is no confirmed reservation ' . $id . '.');
        }

        $this->cache->invalidate(); // after the cancel is saved in PostgreSQL

        // P12: a cancel is a write too: her next reads go to the primary for a while.
        return $this->ownWrites->remember(response()->noContent());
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
            BookingOutcome::DepositDeclined => Problem::response(402, 'DepositDeclined', 'The deposit for this stay could not be taken.'),
            BookingOutcome::PaymentsUnavailable => Problem::response(503, 'NotBooked', 'The payments database did not answer, so nothing was booked.'),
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
