<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Hotel\Reservations\Internal\InMemoryIdempotencyStore;
use App\Hotel\Reservations\RequestHash;
use PHPUnit\Framework\TestCase;

/** P11: the key store's contract - claim, complete, release - on the store the unit tests use. */
final class InMemoryIdempotencyStoreTest extends TestCase
{
    public function test_claim_complete_and_release(): void
    {
        $keys = new InMemoryIdempotencyStore();
        $hash = RequestHash::of('Maya', 'maya@example.com', 'R7', '2026-11-12', '2026-11-14');

        $this->assertTrue($keys->claim('k-7f3a', $hash)->claimed, 'a new key is claimed');
        $keys->complete('k-7f3a', 'R101');

        $again = $keys->claim('k-7f3a', $hash);
        $this->assertFalse($again->claimed, 'the same key is seen before');
        $this->assertSame($hash, $again->storedHash);
        $this->assertSame('R101', $again->storedReservationCode);

        $keys->release('k-7f3a');
        $this->assertTrue($keys->claim('k-7f3a', $hash)->claimed, 'a released key is free again');

        $this->assertSame(md5('Maya|maya@example.com|R7|2026-11-12|2026-11-14'), $hash);
        $this->assertNotSame($hash, RequestHash::of('Maya', 'maya@example.com', 'R8', '2026-11-12', '2026-11-14'));
    }
}
