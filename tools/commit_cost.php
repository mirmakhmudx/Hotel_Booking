<?php

declare(strict_types=1);

/*
 * P12b Step 4: what two-phase commit costs on your laptop.
 *
 * The same small job - one row in the hotel database, one row in the payments database - done 200 times
 * each way, on scratch tables of its own:
 *
 *   one after the other   INSERT, COMMIT in the hotel database; then INSERT, COMMIT in payments
 *   two-phase commit      INSERT in both; PREPARE TRANSACTION in both; the decision row;
 *                         COMMIT PREPARED in both
 *
 * The two ways take turns, so a laptop that slows down halfway slows both alike. The first 20 of each are
 * a warm-up and are not counted. The scratch tables are dropped at the end; the hotel's own tables are
 * never touched. The databases come from .env (DB_* and HOTEL_PAYMENTS_*), as the app's do.
 *
 *   php tools/commit_cost.php
 */

const ROUNDS = 200;
const WARM_UP = 20;

function env_value(string $name, string $default): string
{
    $value = getenv($name);
    if ($value !== false && $value !== '') {
        return $value;
    }
    $lines = @file(__DIR__ . '/../.env', FILE_IGNORE_NEW_LINES) ?: [];
    foreach (array_reverse($lines) as $line) {
        if (str_starts_with($line, $name . '=')) {
            $found = trim(substr($line, strlen($name) + 1), "\"' ");
            return $found === '' ? $default : $found;
        }
    }
    return $default;
}

function connect(string $host, string $port, string $database): PDO
{
    // Autocommit: every statement goes to the server as written, BEGIN and COMMIT included, so what is
    // timed is exactly the SQL below and nothing the driver adds.
    return new PDO("pgsql:host={$host};port={$port};dbname={$database}", env_value('DB_USERNAME', 'postgres'),
        env_value('DB_PASSWORD', ''), [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
}

function one_after_the_other(PDO $hotel, PDO $payments, int $job): void
{
    $hotel->exec('BEGIN');
    $hotel->exec("INSERT INTO cost_bookings VALUES ({$job})");
    $hotel->exec('COMMIT');
    $payments->exec('BEGIN');
    $payments->exec("INSERT INTO cost_payments VALUES ({$job})");
    $payments->exec('COMMIT');
}

function two_phase(PDO $hotel, PDO $payments, int $job): void
{
    $hotel->exec('BEGIN');
    $hotel->exec("INSERT INTO cost_bookings VALUES ({$job})");
    $hotel->exec("PREPARE TRANSACTION 'cost-booking-{$job}'");
    $payments->exec('BEGIN');
    $payments->exec("INSERT INTO cost_payments VALUES ({$job})");
    $payments->exec("PREPARE TRANSACTION 'cost-payment-{$job}'");
    $hotel->exec("INSERT INTO cost_decisions VALUES ({$job}, 'commit')");
    $hotel->exec("COMMIT PREPARED 'cost-booking-{$job}'");
    $payments->exec("COMMIT PREPARED 'cost-payment-{$job}'");
}

function forget_old_runs(PDO $connection): void
{
    // A run that was stopped halfway can leave a promise behind, and a promise holds its table: the DROP
    // TABLE below would wait for it forever. Undo any the last run left.
    foreach ($connection->query("SELECT gid FROM pg_prepared_xacts WHERE gid LIKE 'cost-%' AND database = current_database()") as $row) {
        $connection->exec("ROLLBACK PREPARED '{$row['gid']}'");
    }
}

/** The median and the 95th percentile: the time 190 of the 200 jobs stayed under. @param list<float> $ms */
function summary(array $ms): array
{
    sort($ms);
    $middle = intdiv(count($ms), 2);
    return [($ms[$middle - 1] + $ms[$middle]) / 2, $ms[(int) (count($ms) * 0.95) - 1]];
}

$host = env_value('DB_HOST', '127.0.0.1');
$hotel = connect($host, env_value('DB_PORT', '5432'), env_value('DB_DATABASE', 'hotel_booking'));
$payments = connect(env_value('HOTEL_PAYMENTS_HOST', $host), env_value('HOTEL_PAYMENTS_PORT', env_value('DB_PORT', '5432')),
    env_value('HOTEL_PAYMENTS_DATABASE', 'hotel_payments'));
forget_old_runs($hotel);
forget_old_runs($payments);
$hotel->exec('DROP TABLE IF EXISTS cost_bookings, cost_decisions');
$hotel->exec('CREATE TABLE cost_bookings (id int PRIMARY KEY)');
$hotel->exec('CREATE TABLE cost_decisions (id int PRIMARY KEY, decision text NOT NULL)');
$payments->exec('DROP TABLE IF EXISTS cost_payments');
$payments->exec('CREATE TABLE cost_payments (id int PRIMARY KEY)');

$ways = ['one after the other' => 'one_after_the_other', 'two-phase commit' => 'two_phase'];
$timings = ['one after the other' => [], 'two-phase commit' => []];
$job = 0;
for ($turn = 0; $turn < WARM_UP + ROUNDS; $turn++) {
    foreach ($ways as $name => $run) {
        $job++;
        $started = hrtime(true);
        $run($hotel, $payments, $job);
        if ($turn >= WARM_UP) {
            $timings[$name][] = (hrtime(true) - $started) / 1e6;
        }
    }
}

$hotel->exec('DROP TABLE cost_bookings, cost_decisions');
$payments->exec('DROP TABLE cost_payments');

printf("Booking and deposit, %d times each way, after %d to warm up:\n", ROUNDS, WARM_UP);
$medians = [];
foreach ($timings as $name => $ms) {
    [$median, $slow] = summary($ms);
    $medians[$name] = $median;
    printf("  %-20s  median %.1f ms   95th percentile %.1f ms\n", $name, $median, $slow);
}
printf("Two-phase commit adds %.1f ms to the median booking.\n", $medians['two-phase commit'] - $medians['one after the other']);
