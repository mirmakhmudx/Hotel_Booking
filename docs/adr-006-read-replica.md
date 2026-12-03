# ADR-006: reads that may be a moment old go to a replica

## Status
Accepted (P12)

## Context
The hotel app sends every read and every write to one PostgreSQL. Reads far outnumber writes:
every booking is preceded by searches, and every booking page is refreshed. A second PostgreSQL that
copies the first (a streaming replica, `bin/replica.sh` or the `replica` service in
docker-compose.yml) can take the reads - but it copies a moment later. Measured in
docs/replica-lag.md, the replica was 0 bytes behind when nothing was happening and up to 1164 ms
behind straight after a burst of 200 000 rows (900, 1164, 836 ms). A guest who books and refreshes
within that moment is told her booking does not exist (Step 3 reproduced it by pausing replay: 404,
"There is no reservation R133.", `Hotel-Read-From: replica`).

## Decision
Writes, and every read inside a write, go to the primary: the guest lookup, P09's pre-check and
row lock, P11's idempotency key and the INSERT all run on the default connection, in the booking's
transaction there. The router is never asked inside a booking or a cancel.

Reads that may be a moment old go to the replica (`App\Api\Reads\DatabaseReads`, connection
`replica` in config/database.php):
  - GET /rooms/availability, on a cache miss
  - GET /reservations/{id}

Except for a guest who has just written. A booking (201) or a cancel (204) sets the cookie
`hotel-wrote-at` (milliseconds since 1970, Max-Age 5, httponly, samesite=lax); for 5 seconds after
it, that client's reads go to the primary (`App\Api\Reads\ReadYourWrites`).
`HOTEL_READ_YOUR_WRITES_SECONDS` changes the window. 5 s is about four times the worst burst measured
and thousands of times the lag of one booking. A cookie the server cannot read (not digits, too long)
is no cookie: the worst a forged one can do is send its own reads to the primary.

If the replica is stopped, restarting or refusing connections (SQLSTATE class 08, or 57P01–57P03),
the read is asked again on the primary and a warning is logged. Every read that reached a database
answers with `Hotel-Read-From: primary` or `replica`; a search Redis answered has none.

The primary does not wait for the replica before it confirms a booking (asynchronous replication).

## Consequences
The replica takes every read except those of guests who wrote in the last five seconds. A guest
always sees her own booking and her own cancel on the device she made them from.

Someone else may see the hotel up to the replica's lag behind. A search that misses the cache
straight after a booking can read the replica before it has the booking and put that answer in
Redis, where it stays for the cache's 30 seconds. The guest who acts on it is refused with 409 by the
primary's exclusion constraint, so the room is never sold twice - she is told late. That cached
answer reaches the guest who booked too: her search with the cookie still asks Redis first. Her
booking page is never cached, so it is always right.

The promise belongs to the device. Maya on her laptop has no cookie and reads the replica like anybody else.

Five seconds is a guess about the future: a replica that falls further behind than that (a long
burst, a replica restarting) breaks the promise again.

A replica that takes the connection and then never answers - frozen, or behind a network that drops
packets silently - is not detected. PHP serves one request per worker, so a read waiting on it holds
a worker the bookings also need. `PDO::ATTR_TIMEOUT => 2` limits only the connect; limiting the wait
of the query itself is a timeout (L06.1), which P12 does not add.

If the primary is lost, bookings the replica had not received yet are lost with it: the guest was
told they were made. A replica for reads does not protect bookings.

## Rejected
Every read on the primary: correct, and the replica does nothing.

Waiting for the replica before confirming (`synchronous_commit = remote_apply`): no read is ever
stale, but every booking waits for a second machine, and while the replica is down no booking is
confirmed at all - Step 5 showed Ali's booking waiting 10 seconds with no answer (`wait_event = SyncRep`),
and then saved after the replica came back without Ali being told. P11's Idempotency-Key is what
makes his retry safe.

Remembering the guest's last write position (the LSN) and using the replica only once it has
replayed that far: precise, and no window to guess. It needs a query to the replica on every read
and the position carried in the cookie; worth it when five seconds is too long or too short to be safe.

Laravel's built-in `read`/`write` connection split with `sticky => true`: it sends every SELECT to the
replica, including the reads inside a booking (the pre-check would read a stale copy), and its
"sticky" lasts only for the rest of the same request, not the guest's next request.
