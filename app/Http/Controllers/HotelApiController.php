<?php

declare(strict_types=1);

namespace App\Http\Controllers;

use App\Api\AvailabilityCache;
use App\Api\Saga\BookingSaga;
use App\Api\Saga\SagaAnswer;
use App\Api\Saga\SagaOutcome;
use App\Api\Reads\Reads;
use App\Api\Reads\ReadYourWrites;
use App\Api\Stats;
use App\Hotel\Notifications\CountingNotificationSender;
use App\Hotel\Reservations\BookingOutcome;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\RequestHash;
use App\Hotel\Reservations\SpecialRequestEdit;
use App\Hotel\Reservations\TooMuchContention;
use App\Hotel\Rooms\Room;
use App\Hotel\Rooms\RoomCatalog;
use App\Http\Problem;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Database\Eloquent\Collection;
use Symfony\Component\HttpFoundation\Response;
use Illuminate\Support\Facades\DB;

final class HotelApiController extends Controller
{
    private const FIELDS = ['guestName', 'guestEmail', 'room', 'checkIn', 'checkOut'];

    private const BODY_DETAIL = 'The body must be JSON with guestName, guestEmail, room, checkIn and checkOut.';

    private const DATE_DETAIL = 'checkIn and checkOut must be dates such as 2026-11-12.';

    private const STAY_DETAIL = 'checkOut must be after checkIn.';

    private const BUSY_DETAIL = 'Too many bookings for this room at the same moment. Nothing was saved; try again.';

    private const REUSED_DETAIL = 'This key was used for a different request.';

    private const EDIT_DETAIL = 'The body must be JSON with specialRequest (1 to 200 characters, or null) and basedOn (an object such as {"A": 1}).';

    private const SPECIAL_REQUEST_LIMIT = 200;

    private const MAX_COUNTER = 1_000_000;

    public function __construct(
        private readonly BookingService $booking,
        private readonly RoomCatalog $rooms,
        private readonly Stats $stats,
        private readonly AvailabilityCache $cache,
        private readonly CountingNotificationSender $notifications,
        private readonly Reads $reads,
        private readonly ReadYourWrites $ownWrites,
        private readonly BookingSaga $saga,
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
                'specialRequest' => $found->special_request, // P12c Step 5
                'version' => self::versionJson($found->version ?? []),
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

        // P12c: the booking is a saga - hold, charge, confirm. With an Idempotency-Key the key is claimed in
        // the hold's own transaction (P11). has(), not header(): an empty header is still a key.
        $key = $request->headers->has('Idempotency-Key') ? (string) $request->headers->get('Idempotency-Key') : null;

        try {
            $answer = $this->sagaToHttp($this->saga->book($guest, $room, $stay, $key,
                RequestHash::of($body['guestName'], $body['guestEmail'], $body['room'], $body['checkIn'], $body['checkOut'])));
        } catch (TooMuchContention) {
            // P09: the room was too busy to decide (lock_timeout, deadlock, or every optimistic attempt lost).
            // Nothing was saved, so the guest may simply try again.
            return Problem::response(503, 'Busy', self::BUSY_DETAIL)->header('Retry-After', '1');
        }

        if ($answer->getStatusCode() === 201) {
            $this->ownWrites->remember($answer); // P12: her next reads go to the primary for a while
        }

        return $answer;
    }

    /**
     * P12c Step 5: the guest's special request, with the version it was based on. One counter per machine,
     * compared on every edit: accepted and counted, refused as stale, or kept as a clash for the front desk.
     */
    public function editSpecialRequest(Request $request, string $id): JsonResponse
    {
        // The raw body, not $request->json(): Laravel's ConvertEmptyStringsToNull would turn "" into null.
        $edit = self::parseEdit($request->isJson() ? json_decode($request->getContent(), true) : null, $request->getContent());

        if ($edit === null) {
            return Problem::response(400, 'InvalidRequest', self::EDIT_DETAIL);
        }

        [$text, $basedOn] = $edit;
        $result = DB::transaction(fn (): SpecialRequestEdit => $this->booking->editSpecialRequest($id, $text, $basedOn));

        $answer = match ($result->outcome) {
            'Applied' => response()->json(['id' => $id, 'specialRequest' => $result->text, 'version' => self::versionJson($result->version)]),
            'Stale' => Problem::response(409, 'VersionStale', "Your copy is older than the reservation's: read it again, then make your change."),
            'Clash' => Problem::response(409, 'EditClash', "This change and the reservation's were made without seeing each other. Both are kept; the front desk will decide."),
            'Ahead' => Problem::response(400, 'InvalidRequest', 'basedOn counts changes on machine A that machine A never made.'),
            default => Problem::response(404, 'NotFound', "There is no confirmed reservation {$id}."),
        };

        if ($answer->getStatusCode() === 200) {
            $this->ownWrites->remember($answer); // P12: her next read must show her new version, not the replica's old one
        }

        return $answer;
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

    /** P12c: turns the saga's answer into an HTTP status code and a JSON body (L04). */
    private function sagaToHttp(SagaAnswer $answer): JsonResponse
    {
        if ($answer->outcome === SagaOutcome::Booked) {
            // The confirmation is a row in the same commit as the booking (the outbox): it cannot fail apart.
            return response()->json(['id' => $answer->reservationId, 'status' => 'Confirmed', 'notificationFailed' => false], 201);
        }

        return match (true) {
            $answer->outcome === SagaOutcome::DepositDeclined => Problem::response(402, 'DepositDeclined', 'The card company declined the deposit for this stay. Nothing was taken.'),
            $answer->outcome === SagaOutcome::RoomWithdrawn => Problem::response(409, 'RoomWithdrawn', 'The room went out of service before the booking could be confirmed. Any deposit taken is being refunded.'),
            $answer->outcome === SagaOutcome::DepositUnconfirmed => Problem::response(503, 'DepositUnconfirmed', 'The card company did not answer, so nothing was booked. Any deposit it took will be refunded.'),
            $answer->inProgress => Problem::response(409, 'BookingInProgress', 'This booking is still being made. Send the same request again in a moment.')->header('Retry-After', '1'),
            $answer->keyReused => Problem::response(422, 'IdempotencyKeyReused', self::REUSED_DETAIL),
            $answer->refused === BookingOutcome::Unavailable => Problem::response(409, 'Unavailable', 'The room is booked, or out of service, for at least one night of this stay.'),
            default => Problem::response(400, 'InvalidDates', self::STAY_DETAIL),
        };
    }

    /**
     * The special request and the version it was based on, or null if the body is not that.
     *
     * @return array{0: ?string, 1: array<string, int>}|null
     */
    private static function parseEdit(mixed $body, string $raw): ?array
    {
        if (! is_array($body) || ! array_key_exists('specialRequest', $body) || ! array_key_exists('basedOn', $body)) {
            return null;
        }

        [$text, $basedOn] = [$body['specialRequest'], $body['basedOn']];

        // null is the only way to say "nothing": an empty text is refused, not stored as a second "nothing".
        if ($text !== null && (! is_string($text) || mb_strlen($text) < 1 || mb_strlen($text) > self::SPECIAL_REQUEST_LIMIT)) {
            return null;
        }

        // basedOn must be a JSON object ({} or {"A": 1}); PHP decodes {} and [] alike, so the raw body decides.
        $decoded = json_decode($raw);
        if (! is_array($basedOn) || ! is_object($decoded->basedOn ?? null)) {
            return null;
        }

        foreach ($basedOn as $machine => $count) {
            if (! is_string($machine) || ! is_int($count) || $count < 0 || $count > self::MAX_COUNTER) {
                return null;
            }
        }

        return [$text, $basedOn];
    }

    /** @param  array<string, int>  $version */
    private static function versionJson(array $version): object
    {
        return (object) $version; // {} rather than [] when nothing has changed yet
    }

    private static function parseDate(mixed $text): ?string
    {
        if (! is_string($text) || preg_match('/^([0-9]{4})-([0-9]{2})-([0-9]{2})$/D', $text, $parts) !== 1) {
            return null;
        }

        return checkdate((int) $parts[2], (int) $parts[3], (int) $parts[1]) ? $text : null;
    }
}
