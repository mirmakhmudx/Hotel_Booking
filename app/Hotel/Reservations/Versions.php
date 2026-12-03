<?php

declare(strict_types=1);

namespace App\Hotel\Reservations;

/**
 * P12c Step 5: version vectors - one counter per machine that changed a special request.
 * This app is machine A. The front desk's tablet, which keeps its own copy while the Wi-Fi is down,
 * counts its own changes as B.
 */
final class Versions
{
    public const MACHINE = 'A';

    /**
     * Counter by counter; a machine missing from one side counts as 0 there.
     *
     * @param  array<string, int>  $basedOn
     * @param  array<string, int>  $stored
     */
    public static function compare(array $basedOn, array $stored): Comparison
    {
        $pairs = [];

        foreach (array_keys($basedOn + $stored) as $machine) {
            $pairs[] = [$basedOn[$machine] ?? 0, $stored[$machine] ?? 0];
        }

        $all = static fn (callable $test): bool => array_reduce($pairs, static fn (bool $carry, array $pair): bool => $carry && $test($pair[0], $pair[1]), true);

        return match (true) {
            $all(static fn (int $mine, int $theirs): bool => $mine === $theirs) => Comparison::Same,
            $all(static fn (int $mine, int $theirs): bool => $mine <= $theirs) => Comparison::Older,
            $all(static fn (int $mine, int $theirs): bool => $mine >= $theirs) => Comparison::Newer,
            default => Comparison::Clash,
        };
    }

    /**
     * The version after this machine accepts an edit: every change either side has seen, plus one.
     *
     * @param  array<string, int>  $basedOn
     * @param  array<string, int>  $stored
     * @return array<string, int>
     */
    public static function advance(array $basedOn, array $stored, string $machine = self::MACHINE): array
    {
        $merged = [];

        foreach (array_keys($basedOn + $stored) as $name) {
            $merged[$name] = max($basedOn[$name] ?? 0, $stored[$name] ?? 0);
        }

        $merged[$machine] = ($merged[$machine] ?? 0) + 1;
        ksort($merged);

        return $merged;
    }

    /** @param  array<string, int>  $version  {} for no changes yet, never [] */
    public static function toJson(array $version): string
    {
        return $version === [] ? '{}' : (string) json_encode($version);
    }
}
