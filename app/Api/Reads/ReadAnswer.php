<?php

declare(strict_types=1);

namespace App\Api\Reads;

use Symfony\Component\HttpFoundation\Response;

/**
 * P12: what a read answered, and which database actually answered it: the wiring may send a read to
 * the primary when the replica cannot be reached. The result is an HTTP answer (the booking page) or
 * the rows themselves (the search, which still has to cache and page them).
 */
final readonly class ReadAnswer
{
    public const HEADER = 'Hotel-Read-From';

    public function __construct(
        public mixed $result,
        public ReadFrom $readFrom,
    ) {
    }

    /** An answer, with Hotel-Read-From naming the database that answered this read. */
    public function label(Response $response): Response
    {
        $response->headers->set(self::HEADER, $this->readFrom->value);

        return $response;
    }
}
