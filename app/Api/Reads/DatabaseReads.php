<?php

declare(strict_types=1);

namespace App\Api\Reads;

use App\Hotel\Reservations\BookingService;
use Closure;
use Illuminate\Contracts\Container\Container;
use Illuminate\Database\DatabaseManager;
use Illuminate\Database\QueryException;

/**
 * P12: one read, on the database the API asked for. No transaction is opened and nothing is saved:
 * a read changes nothing. If the replica fails to answer - stopped, restarting, refusing
 * connections - the read is asked again on the primary, which always has the answer, and
 * Hotel-Read-From says so.
 *
 * Eloquent models ask the default connection, so the read runs with DB::usingConnection(): for the
 * length of this one read the default connection is the replica, then it is put back.
 */
final class DatabaseReads implements Reads
{
    public function __construct(
        private readonly Container $app,
        private readonly DatabaseManager $db,
        private readonly string $primary,
        private readonly string $replica,
    ) {
    }

    public function run(ReadFrom $wanted, Closure $work): ReadAnswer
    {
        if ($wanted === ReadFrom::Replica) {
            try {
                return new ReadAnswer($this->readOn($this->replica, $work), ReadFrom::Replica);
            } catch (QueryException $error) {
                if (! self::cannotAnswer($error)) {
                    throw $error; // anything else is a bug, and is not hidden
                }

                logger()->warning('The replica did not answer (' . $error->getPrevious()?->getMessage() . '); reading from the primary.');
                $this->db->purge($this->replica); // the next read connects again, instead of reusing a dead connection
            }
        }

        return new ReadAnswer($this->readOn($this->primary, $work), ReadFrom::Primary);
    }

    private function readOn(string $connection, Closure $work): mixed
    {
        return $this->db->usingConnection($connection, fn (): mixed => $work($this->app->make(BookingService::class)));
    }

    /**
     * The database could not be reached or stopped mid-query: SQLSTATE class 08 (connection exception),
     * or 57P01-57P03 (shutting down, crashed, not accepting connections yet).
     */
    private static function cannotAnswer(QueryException $error): bool
    {
        $state = (string) $error->getCode();

        return str_starts_with($state, '08') || in_array($state, ['57P01', '57P02', '57P03'], true)
            || str_contains($error->getMessage(), 'Connection refused')
            || str_contains($error->getMessage(), 'server closed the connection');
    }
}
