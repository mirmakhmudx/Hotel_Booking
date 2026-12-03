<?php

declare(strict_types=1);

namespace App\Api\Commit;

use Illuminate\Database\Connection;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12b: the coordinator's log - the decisions table in the hotel database.
 *
 * Each decision is its own short transaction on the coordinator's own connection (hotel_commits), so it
 * is committed - and readable by anybody - before either database is told to finish.
 */
final class PostgresDecisionLog implements DecisionLog
{
    public function __construct(private readonly Connection $commits)
    {
    }

    public function write(string $job, string $decision): bool
    {
        try {
            $this->commits->insert('INSERT INTO decisions (reservation_id, decision) VALUES (?, ?)', [$job, $decision]);

            return true;
        } catch (QueryException|PDOException $error) {
            error_log("The decision {$decision} for {$job} was not written (" . strtok($error->getMessage(), "\n") . ').');

            return false;
        }
    }
}
