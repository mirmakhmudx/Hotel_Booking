<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Payments\CardCompany;
use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;
use Throwable;

/**
 * P12c: the saga against the card company's real database (hotel_payments_test, made by
 * bash bin/payments.sh setup). Skipped when that database is missing.
 */
final class CardCompanyPostgresTest extends TestCase
{
    use DatabaseTruncation;

    private const NORA = ['guestName' => 'Nora', 'guestEmail' => 'nora@example.com', 'room' => 'R8', 'checkIn' => '2026-11-20', 'checkOut' => '2026-11-22'];

    protected function setUp(): void
    {
        parent::setUp();

        try {
            DB::connection('payments')->unprepared(<<<'SQL'
                TRUNCATE charges;
                UPDATE accounts SET closed = false, balance = CASE guest_email WHEN 'ali@example.com' THEN 100 ELSE 500 END;
                SQL);
        } catch (Throwable $error) {
            $this->markTestSkipped('No card company test database (bash bin/payments.sh setup): ' . strtok($error->getMessage(), "\n"));
        }

        config(['hotel.payments' => 'postgres']);
        $this->app->forgetInstance(CardCompany::class);
        Room::create(['number' => 'R8', 'type' => 'Deluxe']);
    }

    public function test_a_booking_is_charged_once_under_its_request_id(): void
    {
        $this->postJson('/reservations', self::NORA)->assertCreated()->assertJsonPath('id', 'R101');

        $this->assertSame([['c-R101', 'charge', '240.00']], $this->charges());
        $this->assertSame('260.00', $this->balance('nora@example.com'));
    }

    public function test_a_declined_charge_is_kept_as_a_decision(): void
    {
        $this->postJson('/reservations', ['guestName' => 'Ali', 'guestEmail' => 'ali@example.com'] + self::NORA)->assertStatus(402);

        $this->assertSame([['c-R101', 'declined', '0.00']], $this->charges());
        $this->assertSame('100.00', $this->balance('ali@example.com'));
    }

    public function test_a_refund_to_a_closed_card_is_refused_and_the_run_is_stuck(): void
    {
        // The front desk takes R8 out of service and Nora's card is closed - both after the charge.
        DB::statement("CREATE FUNCTION p12c_out_of_service() RETURNS trigger LANGUAGE plpgsql AS \$\$
            BEGIN UPDATE rooms SET in_service = false WHERE number = 'R8'; RETURN NEW; END \$\$");
        DB::statement("CREATE TRIGGER p12c_after_charge AFTER UPDATE OF state ON saga_runs FOR EACH ROW WHEN (NEW.state = 'charged') EXECUTE FUNCTION p12c_out_of_service()");
        DB::connection('payments')->statement("CREATE OR REPLACE FUNCTION p12c_close() RETURNS trigger LANGUAGE plpgsql AS \$\$
            BEGIN NEW.closed := true; RETURN NEW; END \$\$");
        DB::connection('payments')->statement("CREATE TRIGGER p12c_close_after_charge BEFORE UPDATE OF balance ON accounts FOR EACH ROW WHEN (NEW.balance < OLD.balance) EXECUTE FUNCTION p12c_close()");

        try {
            $this->postJson('/reservations', self::NORA)->assertStatus(409)->assertJsonPath('title', 'RoomWithdrawn');

            $run = DB::table('saga_runs')->first();
            $this->assertSame(['stuck', 'RoomWithdrawn', 'refund r-R101 refused: the card is closed'], [$run->state, $run->outcome, $run->note]);
            $this->assertSame([['c-R101', 'charge', '240.00']], $this->charges(), 'no refund row: the 240 is still owed');
            $this->assertSame('260.00', $this->balance('nora@example.com'));
        } finally {
            DB::connection('payments')->statement('DROP TRIGGER IF EXISTS p12c_close_after_charge ON accounts');
            DB::connection('payments')->statement('DROP FUNCTION IF EXISTS p12c_close()');
            DB::statement('DROP TRIGGER IF EXISTS p12c_after_charge ON saga_runs');
            DB::statement('DROP FUNCTION IF EXISTS p12c_out_of_service()');
        }
    }

    /** @return list<array{0: string, 1: string, 2: string}> */
    private function charges(): array
    {
        return DB::connection('payments')->table('charges')->orderBy('request_id')->get()
            ->map(fn ($row): array => [$row->request_id, $row->kind, (string) $row->amount])->all();
    }

    private function balance(string $email): string
    {
        return (string) DB::connection('payments')->table('accounts')->where('guest_email', $email)->value('balance');
    }
}
