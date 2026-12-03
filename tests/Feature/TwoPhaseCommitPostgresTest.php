<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Payments\PaymentService;
use App\Hotel\Reservations\Reservation;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;
use Throwable;

/**
 * P12b: the real thing - the hotel test database and the payments test database (hotel_payments_test,
 * made by bin/payments.sh setup), with PREPARE TRANSACTION, the decisions table and COMMIT PREPARED.
 * Skipped when that database is missing or the server allows no prepared transactions.
 */
final class TwoPhaseCommitPostgresTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    protected function setUp(): void
    {
        parent::setUp();

        try {
            $allowed = (int) DB::connection('payments')->scalar('SHOW max_prepared_transactions');
        } catch (Throwable $error) {
            $this->markTestSkipped('No payments test database (bash bin/payments.sh setup): ' . strtok($error->getMessage(), "\n"));
        }

        if ($allowed === 0) {
            $this->markTestSkipped('max_prepared_transactions is 0: run bash bin/payments.sh setup.');
        }

        // The accounts as db/payments.sql opens them, and no payments.
        DB::connection('payments')->unprepared(<<<'SQL'
            TRUNCATE payments;
            UPDATE accounts SET balance = CASE guest_email WHEN 'ali@example.com' THEN 100 ELSE 500 END;
            SQL);
        config(['hotel.payments' => 'postgres']);
        $this->app->forgetInstance(PaymentService::class);

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
    }

    protected function tearDown(): void
    {
        // A promise left behind would hold its rows, and the next test's TRUNCATE would wait for it forever.
        foreach (DB::connection('payments_commits')->select('SELECT gid FROM pg_prepared_xacts') as $left) {
            DB::connection('payments_commits')->unprepared("ROLLBACK PREPARED '{$left->gid}'");
        }

        parent::tearDown();
    }

    public function test_a_booking_and_its_deposit_commit_on_both_databases(): void
    {
        $this->postJson('/reservations', self::MAYA)->assertCreated()->assertJsonPath('id', 'R101');

        $this->assertSame(1, Reservation::query()->count());
        $this->assertSame([['R101', 'commit']], $this->decisions());
        $this->assertSame('260.00', $this->balance('maya@example.com'));
        $this->assertSame(['R101'], DB::connection('payments')->table('payments')->pluck('reservation_id')->all());
        $this->assertSame(0, $this->stillPrepared());
    }

    public function test_a_guest_who_cannot_pay_books_nothing_anywhere(): void
    {
        $this->postJson('/reservations', ['guestName' => 'Ali', 'guestEmail' => 'ali@example.com'] + self::MAYA)
            ->assertStatus(402)->assertJsonPath('title', 'DepositDeclined');

        $this->assertSame(0, Reservation::query()->count());
        $this->assertSame([], $this->decisions(), 'nothing to decide: nothing was prepared');
        $this->assertSame('100.00', $this->balance('ali@example.com'));
        $this->assertSame(0, $this->stillPrepared());
    }

    public function test_a_stopped_payments_database_books_nothing(): void
    {
        config(['database.connections.payments.port' => '1']); // nothing listens there: a stopped database
        DB::purge('payments');

        $this->postJson('/reservations', self::MAYA)->assertStatus(503)->assertJsonPath('title', 'NotBooked');

        $this->assertSame(0, Reservation::query()->count());
        $this->assertSame([], $this->decisions());
    }

    public function test_a_database_that_cannot_promise_aborts_both_and_leaves_another_jobs_promise_alone(): void
    {
        // Another job already holds the name booking-R101 on the hotel database: PREPARE answers 42710.
        DB::connection('hotel_commits')->unprepared("BEGIN; PREPARE TRANSACTION 'booking-R101'");

        try {
            $this->postJson('/reservations', self::MAYA)->assertStatus(503)->assertJsonPath('title', 'NotBooked');

            $this->assertSame(0, Reservation::query()->count(), 'the booking was rolled back');
            $this->assertSame([['R101', 'abort']], $this->decisions());
            $this->assertSame('500.00', $this->balance('maya@example.com'), 'the payments side was never asked, and rolled back');
            $this->assertSame(['booking-R101'], DB::connection('hotel_commits')->table('pg_prepared_xacts')->pluck('gid')->all(),
                'the other job\'s promise is still there: a database that said no out loud is not told to undo the name');
        } finally {
            DB::connection('hotel_commits')->unprepared("ROLLBACK PREPARED 'booking-R101'");
        }
    }

    /** @return list<array{0: string, 1: string}> */
    private function decisions(): array
    {
        return DB::table('decisions')->orderBy('reservation_id')->get()
            ->map(fn ($row): array => [$row->reservation_id, $row->decision])->all();
    }

    private function balance(string $email): string
    {
        return (string) DB::connection('payments')->table('accounts')->where('guest_email', $email)->value('balance');
    }

    private function stillPrepared(): int
    {
        return (int) DB::connection('payments_commits')->scalar('SELECT count(*) FROM pg_prepared_xacts');
    }
}
