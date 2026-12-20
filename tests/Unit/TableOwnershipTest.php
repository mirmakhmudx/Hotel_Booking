<?php

declare(strict_types=1);

namespace Tests\Unit;

use FilesystemIterator;
use PHPUnit\Framework\TestCase;
use RecursiveDirectoryIterator;
use RecursiveIteratorIterator;

/**
 * P14 Step 4: the test that locks Notifications' door. It reads the source files and lists every table each
 * one's SQL names, then checks two rules. Only Notifications touches its table, notifications.emails; and
 * Notifications touches no table outside its own schema.
 *
 * app/Providers and the tests are not read: the providers only wire the modules together (Laravel's main),
 * and a test may look anywhere. The migrations are not read either: they build the database, as db/init.sql
 * does in the sheet.
 */
final class TableOwnershipTest extends TestCase
{
    private const SOURCE = 'app/';

    private const MODULE = 'app/Hotel/Notifications/';

    private const WIRING = 'app/Providers/';

    // A table named after an SQL keyword: FROM, INTO, UPDATE or JOIN, in capitals as all the app's SQL is.
    private const TABLE = '/\b(?:FROM|INTO|UPDATE|JOIN)\s+([a-z_][a-z0-9_]*(?:\.[a-z_][a-z0-9_]*)?)/';

    public function test_only_notifications_touches_its_table(): void
    {
        $reaches = $this->reaches(
            fn (string $file): bool => ! str_starts_with($file, self::MODULE),
            fn (string $table): bool => self::ownedByNotifications($table),
        );

        $this->assertSame([], $reaches, 'Only Notifications may touch notifications.emails');
    }

    public function test_notifications_touches_only_its_own_schema(): void
    {
        $reaches = $this->reaches(
            fn (string $file): bool => str_starts_with($file, self::MODULE),
            fn (string $table): bool => ! str_starts_with($table, 'notifications.'),
        );

        $this->assertSame([], $reaches, 'Notifications may touch only tables in the notifications schema');
    }

    private static function ownedByNotifications(string $table): bool
    {
        return str_starts_with($table, 'notifications.') || $table === 'emails';
    }

    /**
     * Every table a file names that the rule says it must not, as "<file> touches <table>".
     *
     * @param  callable(string): bool  $inScope
     * @param  callable(string): bool  $forbidden
     * @return list<string>
     */
    private function reaches(callable $inScope, callable $forbidden): array
    {
        $found = [];

        foreach ($this->files() as $file) {
            if (! $inScope($file)) {
                continue;
            }

            foreach ($this->tablesIn($file) as $table) {
                if ($forbidden($table)) {
                    $found[] = $file . ' touches ' . $table;
                }
            }
        }

        return $found;
    }

    /** @return list<string> */
    private function tablesIn(string $file): array
    {
        preg_match_all(self::TABLE, (string) file_get_contents(self::root() . '/' . $file), $matches);

        return $matches[1];
    }

    /**
     * Every .php file under app/, as a path from the project folder with forward slashes - except the wiring.
     *
     * @return list<string>
     */
    private function files(): array
    {
        $root = self::root();
        $files = [];

        foreach (new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root . '/' . self::SOURCE, FilesystemIterator::SKIP_DOTS)) as $file) {
            $path = str_replace('\\', '/', substr($file->getPathname(), strlen($root) + 1));

            if ($file->isFile() && $file->getExtension() === 'php' && ! str_starts_with($path, self::WIRING)) {
                $files[] = $path;
            }
        }

        sort($files);
        $this->assertNotSame([], $files, 'No PHP files found under ' . self::SOURCE);

        return $files;
    }

    private static function root(): string
    {
        return dirname(__DIR__, 2);
    }
}
