<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Api\Reads\ReadFrom;
use App\Api\Reads\ReadYourWrites;
use Illuminate\Http\Request;
use Illuminate\Http\Response;
use PHPUnit\Framework\TestCase;

/** P12: the router reads one cookie and one clock. A cookie it cannot read is no cookie. */
final class ReadYourWritesTest extends TestCase
{
    public function test_the_cookie_names_the_write_time_and_only_a_readable_young_one_sends_reads_to_the_primary(): void
    {
        $now = 1_794_474_000_000;
        $router = new ReadYourWrites(fn (): int => $now, 5);

        $cookie = $router->remember(new Response())->headers->getCookies()[0];
        $this->assertSame(['hotel-wrote-at', '1794474000000', 5, true, 'lax'], [
            $cookie->getName(), $cookie->getValue(), $cookie->getMaxAge(), $cookie->isHttpOnly(), $cookie->getSameSite(),
        ]);

        $ask = fn (?string $value): ReadFrom => $router->choose(Request::create('/reservations/R101', cookies: $value === null ? [] : ['hotel-wrote-at' => $value]));

        $this->assertSame(ReadFrom::Replica, $ask(null));
        $this->assertSame(ReadFrom::Primary, $ask((string) ($now - 4_999)));
        $this->assertSame(ReadFrom::Replica, $ask((string) ($now - 5_000)));
        foreach (['', '+5', ' 5', '1_0', 'abc', '1.5', str_repeat('9', 16), str_repeat('9', 4000)] as $forged) {
            $this->assertSame(ReadFrom::Replica, $ask($forged), 'forged cookie: ' . substr($forged, 0, 20));
        }
    }
}
