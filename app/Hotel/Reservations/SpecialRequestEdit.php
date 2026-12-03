<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/** P12c Step 5: what happened to one edit - Applied, Stale, Clash, Ahead or NotFound. */
final readonly class SpecialRequestEdit
{
    /** @param  array<string, int>  $version */
    public function __construct(
        public string $outcome,
        public ?string $text = null,
        public array $version = [],
    ) {
    }
}
