<?php

declare(strict_types=1);

namespace App\Api\Commit;

/**
 * P12b: one database in a two-phase commit, holding one request's open transaction.
 * Its global transaction is "<name>-<job>": booking-R101, payment-R101.
 */
interface Participant
{
    public function name(): string;

    /** PREPARE TRANSACTION: keep the work and the locks, and promise to be able to finish. True = yes. */
    public function prepare(string $gid): bool;

    /** COMMIT PREPARED. False when it did not go through: the job is then finished by hand, never undone. */
    public function commitPrepared(string $gid): bool;

    /** ROLLBACK PREPARED, when a promise of ours may exist under this name. */
    public function rollbackPrepared(string $gid): void;
}
