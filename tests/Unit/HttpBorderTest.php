<?php

declare(strict_types=1);

namespace Tests\Unit;

use PHPUnit\Framework\TestCase;

/** The fourth border: the HTTP API and the cache code may use the modules' public contracts, never their Internal code. */
final class HttpBorderTest extends TestCase
{
    public function test_the_http_api_uses_only_the_public_contracts_of_the_modules(): void
    {
        $root = dirname(__DIR__, 2);
        $files = array_merge(
            glob($root . '/app/Http/{*,*/*}.php', GLOB_BRACE) ?: [],
            glob($root . '/app/Api/*.php') ?: [],
        );
        $violations = [];

        foreach ($files as $file) {
            if (preg_match_all('/App\\\\Hotel\\\\\w+\\\\Internal\\\\\w+/', (string) file_get_contents($file), $matches) > 0) {
                foreach ($matches[0] as $name) {
                    $violations[] = substr($file, strlen($root) + 1) . ' uses ' . $name;
                }
            }
        }

        $this->assertGreaterThan(0, count($files), 'No PHP files found in app/Http and app/Api');
        $this->assertSame([], $violations);
    }

    /**
     * P06 rule, written down after P09: outside the modules, only the wiring (app/Providers) and the
     * console tools (app/Console: the demo, the race and their helpers, the PHP version of Program.cs)
     * may name a module's Internal code. Everything else in app/, routes/ and tools/ uses public contracts.
     */
    public function test_only_the_wiring_and_the_console_tools_name_internal_code(): void
    {
        $root = dirname(__DIR__, 2);
        $allowed = ['app/Hotel/', 'app/Providers/', 'app/Console/'];
        $violations = [];
        $checked = 0;

        foreach (['app', 'routes', 'tools'] as $folder) {
            if (! is_dir($root . '/' . $folder)) {
                continue;
            }

            $files = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($root . '/' . $folder, \FilesystemIterator::SKIP_DOTS));

            foreach ($files as $file) {
                $shown = str_replace('\\', '/', substr($file->getPathname(), strlen($root) + 1));

                if (! $file->isFile() || $file->getExtension() !== 'php') {
                    continue;
                }

                foreach ($allowed as $prefix) {
                    if (str_starts_with($shown, $prefix)) {
                        continue 2;
                    }
                }

                $checked++;

                if (preg_match_all('/App\\\\Hotel\\\\\w+\\\\Internal\\\\\w+/', (string) file_get_contents($file->getPathname()), $matches) > 0) {
                    foreach ($matches[0] as $name) {
                        $violations[] = $shown . ' uses ' . $name;
                    }
                }
            }
        }

        $this->assertGreaterThan(0, $checked, 'No PHP files found outside the modules');
        $this->assertSame([], $violations);
    }
}
