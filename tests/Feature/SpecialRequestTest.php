<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Hotel\Rooms\Room;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;
use Illuminate\Testing\TestResponse;
use Tests\TestCase;

/** P12c Step 5: one counter per machine, compared on every edit. */
final class SpecialRequestTest extends TestCase
{
    use DatabaseTruncation;

    private const MAYA = ['guestName' => 'Maya', 'guestEmail' => 'maya@example.com', 'room' => 'R7', 'checkIn' => '2026-11-12', 'checkOut' => '2026-11-14'];

    protected function setUp(): void
    {
        parent::setUp();

        Room::create(['number' => 'R7', 'type' => 'Standard']);
        $this->postJson('/reservations', self::MAYA)->assertCreated();
    }

    public function test_an_edit_based_on_the_stored_version_is_accepted_and_counted(): void
    {
        $accepted = $this->edit('late checkout', '{}');

        $accepted->assertOk();
        $this->assertSame('{"id":"R101","specialRequest":"late checkout","version":{"A":1}}', $accepted->getContent());
    }

    public function test_an_edit_based_on_an_older_version_is_refused(): void
    {
        $this->edit('late checkout', '{}');

        $stale = $this->edit('early check-in', '{}'); // read before the late checkout was saved

        $stale->assertStatus(409)->assertJsonPath('title', 'VersionStale');
    }

    public function test_two_edits_that_never_saw_each_other_are_both_kept(): void
    {
        $this->edit('late checkout', '{}'); // machine A: now {"A": 1}

        $clash = $this->edit('extra bed', '{"B":1}'); // the tablet, machine B, offline

        $clash->assertStatus(409)->assertJsonPath('title', 'EditClash');
        $this->assertSame([['R101', 'late checkout', '{"A": 1}', 'extra bed', '{"B": 1}']], DB::table('clashes')->get()
            ->map(fn ($row): array => [$row->reservation_id, $row->kept_request, $row->kept_version, $row->other_request, $row->other_version])->all());
        $this->getJson('/reservations/R101')->assertJsonPath('specialRequest', 'late checkout');
    }

    private function edit(string $text, string $basedOn): TestResponse
    {
        return $this->call('PUT', '/reservations/R101/special-request', [], [], [], ['CONTENT_TYPE' => 'application/json', 'HTTP_ACCEPT' => 'application/json'],
            '{"specialRequest":' . json_encode($text) . ',"basedOn":' . $basedOn . '}');
    }
}
