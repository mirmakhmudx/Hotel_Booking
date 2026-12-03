<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/** P12c Step 5: how the version an edit was based on compares with the stored one. */
enum Comparison: string
{
    case Same = 'same';   // the edit saw exactly what is stored
    case Older = 'older'; // the edit missed a change that is stored: refuse it
    case Newer = 'newer'; // the edit saw everything stored, and more
    case Clash = 'clash'; // each side has a change the other never saw: keep both
}
