<?php

declare(strict_types=1);

namespace App\Api\Commit;

use Illuminate\Database\Connection;
use Illuminate\Database\QueryException;
use PDOException;

/**
 * P12b: one PostgreSQL database in a two-phase commit.
 *
 * $request is the request's own connection, with its transaction open: PREPARE TRANSACTION turns that
 * transaction into a promise. $commits is the coordinator's own connection to the same database:
 * COMMIT PREPARED may not run inside a transaction block, and must never wait behind a request.
 */
final class PostgresParticipant implements Participant
{
    /** SQLSTATE 42704: there is no prepared transaction with that name. */
    private const UNDEFINED_OBJECT = '42704';

    /** True when PostgreSQL itself answered PREPARE with an error: then this transaction made no promise. */
    private bool $answeredNo = false;

    public function __construct(
        private readonly string $name,
        private readonly Connection $request,
        private readonly Connection $commits,
    ) {
    }

    public function name(): string
    {
        return $this->name;
    }

    public function prepare(string $gid): bool
    {
        try {
            // $gid is built from a reservation code the sequence handed out (R101), never from the request body.
            $this->request->unprepared("PREPARE TRANSACTION '{$gid}'");

            return true;
        } catch (QueryException|PDOException $error) {
            $state = (string) $error->getCode();
            $this->answeredNo = $state !== '' && ! str_starts_with($state, '08') && ! str_starts_with($state, '57');
            error_log("{$gid} did not promise (" . self::oneLine($error) . ').');

            return false;
        } finally {
            // After PREPARE (or a failed one, which PostgreSQL turns into a ROLLBACK) the session has no
            // transaction any more. Laravel still counts one; rollBack() only resets its count, because
            // PDO sees no transaction to roll back.
            $this->request->rollBack(0);
        }
    }

    public function commitPrepared(string $gid): bool
    {
        try {
            $this->commits->unprepared("COMMIT PREPARED '{$gid}'");

            return true;
        } catch (QueryException|PDOException $error) {
            error_log("COMMIT PREPARED '{$gid}' failed (" . self::oneLine($error) . ').');

            return false;
        }
    }

    public function rollbackPrepared(string $gid): void
    {
        if ($this->answeredNo) {
            // It said no out loud, so there is no promise of ours under this name - and undoing the
            // name could undo somebody else's job. Only a lost answer may hide a promise that landed.
            return;
        }

        try {
            $this->commits->unprepared("ROLLBACK PREPARED '{$gid}'");
        } catch (QueryException|PDOException $error) {
            if ((string) $error->getCode() !== self::UNDEFINED_OBJECT) {
                error_log("Not finished: ROLLBACK PREPARED '{$gid}' failed (" . self::oneLine($error) . '); undo it by hand.');
            }
        }
    }

    private static function oneLine(\Throwable $error): string
    {
        return strtok($error->getMessage(), "\n") ?: $error::class;
    }
}
