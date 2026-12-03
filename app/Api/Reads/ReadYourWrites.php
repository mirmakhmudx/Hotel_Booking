<?php

declare(strict_types=1);

namespace App\Api\Reads;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Cookie;
use Symfony\Component\HttpFoundation\Response;

/**
 * P12: read your own writes. After a guest books or cancels, her reads go to the primary for a few
 * seconds, because the replica may not have her change yet. Everyone else keeps reading the replica.
 *
 * The note lives in a cookie on the guest's side, not in this process: it comes back with her next
 * request to whichever instance answers it, and it ends with her session - open the site on another
 * device and she is a new reader, like everybody else.
 */
final class ReadYourWrites
{
    public const COOKIE = 'hotel-wrote-at';

    /** Milliseconds since 1970 fit in 15 digits until the year 33658; more digits are not a time this server wrote. */
    private const WHOLE_MS = '/^[0-9]{1,15}$/D';

    /**
     * @param  Closure(): int  $nowMs  the clock, in milliseconds since 1970 - a test moves it by hand
     */
    public function __construct(
        private readonly Closure $nowMs,
        public readonly int $windowSeconds,
    ) {
    }

    public static function systemClock(int $windowSeconds): self
    {
        return new self(static fn (): int => (int) floor(microtime(true) * 1000), $windowSeconds);
    }

    /** Called after a booking or a cancel has been saved on the primary. */
    public function remember(Response $response): Response
    {
        $wroteAtMs = ($this->nowMs)();

        $response->headers->setCookie(Cookie::create(
            self::COOKIE,
            (string) $wroteAtMs,
            time() + $this->windowSeconds, // Max-Age = the window, on the real clock the browser keeps
            '/',
            null,
            false,
            true,   // httponly
            false,
            Cookie::SAMESITE_LAX,
        ));

        return $response;
    }

    /**
     * The primary while her note is younger than the window, the replica otherwise. A note this
     * server cannot read is no note: the worst a forged cookie can do is send its own reads to the primary.
     */
    public function choose(Request $request): ReadFrom
    {
        $text = $request->cookies->get(self::COOKIE);

        if (! is_string($text) || preg_match(self::WHOLE_MS, $text) !== 1) {
            return ReadFrom::Replica;
        }

        $ageMs = ($this->nowMs)() - (int) $text;

        return $ageMs < $this->windowSeconds * 1000 ? ReadFrom::Primary : ReadFrom::Replica;
    }
}
