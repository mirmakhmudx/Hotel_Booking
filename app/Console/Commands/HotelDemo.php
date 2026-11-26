<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Hotel\Notifications\Internal\EmailNotificationSender;
use App\Hotel\Reservations\BookingService;
use App\Hotel\Reservations\ConcurrencyStrategy;
use App\Hotel\Reservations\DateRange;
use App\Hotel\Reservations\Guest;
use App\Hotel\Reservations\Internal\InMemoryReservationStore;
use App\Hotel\Rooms\Internal\InMemoryRoomCatalog;
use App\Hotel\Rooms\Room;
use App\Hotel\Support\FiberPause;
use App\Hotel\Support\FiberScheduler;
use App\Hotel\Support\NullPause;
use App\Hotel\Support\Pause;
use Illuminate\Console\Command;
use Illuminate\Support\Collection;

/**
 * The P03 demo and the --race demo, on the LIST store (in memory), as in the activity sheets.
 * It never touches PostgreSQL: it does not delete reservations and it never lifts the
 * database constraint. The real race against the database is hotel:race and tools/race-http.php.
 */
final class HotelDemo extends Command
{
    protected $signature = 'hotel:demo
        {--race : Two guests book the same room at the same moment}
        {--unprotected : With --race: show the version 1 bug (check, gap, save) instead of the repair}';

    protected $description = 'P03 demo: the requirement examples, or --race: two guests book the same room at once (in memory, the database is not touched)';

    private InMemoryReservationStore $store;

    private Room $r7;

    private Room $r8;

    public function handle(): int
    {
        $this->store = new InMemoryReservationStore();
        $this->r7 = (new Room(['number' => 'R7', 'type' => 'Standard']))->forceFill(['id' => 1]);
        $this->r8 = (new Room(['number' => 'R8', 'type' => 'Deluxe']))->forceFill(['id' => 2]);

        return $this->option('race') ? $this->runRace() : $this->runDemo();
    }

    private function runDemo(): int
    {
        $email = new EmailNotificationSender();
        $service = $this->service($email, new NullPause(), ConcurrencyStrategy::RowLock);
        $maya = $this->guest(1, 'Maya');
        $omar = $this->guest(2, 'Omar');
        $nora = $this->guest(3, 'Nora');

        $this->line('Free rooms 12-14 Nov: ' . $this->names($service->findFreeRooms($this->nov(12, 14))));
        $this->line('Maya books R7 12-14 Nov: ' . $service->reserve($maya, $this->r7, $this->nov(12, 14)));
        $this->line('Omar books R7 13-15 Nov: ' . $service->reserve($omar, $this->r7, $this->nov(13, 15)));
        $this->line('Nora books R7 14-16 Nov: ' . $service->reserve($nora, $this->r7, $this->nov(14, 16)));
        $this->line('Omar books R8 15-15 Nov: ' . $service->reserve($omar, $this->r8, $this->nov(15, 15)));
        $this->line('Free rooms 12-14 Nov: ' . $this->names($service->findFreeRooms($this->nov(12, 14))));
        $this->line('Maya cancels R101: ' . $this->boolText($service->cancel('R101')));
        $this->line('Free rooms 12-14 Nov: ' . $this->names($service->findFreeRooms($this->nov(12, 14))));
        $this->line('Confirmation emails sent: ' . $email->sent());

        return self::SUCCESS;
    }

    private function runRace(): int
    {
        // P09: the configured strategy (HOTEL_CONCURRENCY, default lock). The list store checks and saves
        // with no gap in between, which is its in-process lock. --unprotected brings the gap back.
        $strategy = $this->option('unprotected')
            ? ConcurrencyStrategy::Unprotected
            : ConcurrencyStrategy::from((string) config('hotel.concurrency', 'lock'));

        // Each request spends half a second between checking and saving (only the unprotected one pauses).
        $service = $this->service(new EmailNotificationSender(), new FiberPause(500), $strategy);
        $maya = $this->guest(1, 'Maya');
        $omar = $this->guest(2, 'Omar');
        $stay = $this->nov(12, 14);
        $results = [];

        $this->line('Maya and Omar both book R7 for 12-14 Nov at the same moment...');

        $scheduler = new FiberScheduler();
        $scheduler->spawn(0, function () use (&$results, $service, $maya, $stay): void {
            $results['Maya'] = $service->reserve($maya, $this->r7, $stay);
        });
        $scheduler->spawn(100, function () use (&$results, $service, $omar, $stay): void { // Omar clicks a moment after Maya
            $results['Omar'] = $service->reserve($omar, $this->r7, $stay);
        });
        $scheduler->run();

        $this->line("Maya: {$results['Maya']}");
        $this->line("Omar: {$results['Omar']}");

        $confirmed = $this->store->countConfirmed($this->r7, $stay);
        $this->line("Confirmed reservations for R7 on 12-14 Nov: {$confirmed}");
        $this->line($confirmed > 1
            ? 'Double booking! Both requests checked before either one saved.'
            : 'Only one guest has R7.');

        return self::SUCCESS;
    }

    private function service(EmailNotificationSender $email, Pause $pause, ConcurrencyStrategy $strategy): BookingService
    {
        return new BookingService(
            new InMemoryRoomCatalog([$this->r7, $this->r8]),
            $this->store,
            $email,
            $pause,
            $strategy,
        );
    }

    private function nov(int $checkIn, int $checkOut): DateRange
    {
        return new DateRange(sprintf('2026-11-%02d', $checkIn), sprintf('2026-11-%02d', $checkOut));
    }

    private function guest(int $id, string $name): Guest
    {
        return (new Guest(['name' => $name, 'email' => strtolower($name) . '@example.com']))->forceFill(['id' => $id]);
    }

    /** @param Collection<int, Room> $rooms */
    private function names(Collection $rooms): string
    {
        return $rooms->pluck('number')->implode(', ');
    }

    private function boolText(bool $value): string
    {
        return $value ? 'True' : 'False';
    }
}
