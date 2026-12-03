# How far behind the replica runs

Measured with `bash bin/replica.sh lag` on the MacBook Pro: PostgreSQL 16.15 (Homebrew), the primary on
5432 and one streaming replica on 5434 (`bash bin/replica.sh setup`), both on the same laptop.

| Moment | replay_lag | bytes_behind |
| --- | --- | --- |
| Nothing happening | 1.109 s (old) | 0 |
| Straight after inserting 200 000 rows | 0.268 s | 8 663 048 |
| One second later | 0.060 s | 0 |

Three bursts of 200 000 rows took **900, 1164 and 836 ms** until the replica had the last row
(measured from the app's side: the INSERT started, then `SELECT count(*)` on the replica polled until
it answered 200 000).

The first row shows why one number cannot be trusted on its own: with nothing happening, replay_lag
said 1.1 seconds while bytes_behind said 0. The replica had just been started again after three days
(`check` showed `state = catchup`), and replay_lag keeps the lag of the last change it confirmed until
a new one arrives. Straight after the burst it was the other way round: replay_lag said 0.27 s while
8.6 MB were still not applied. So **I trust bytes_behind**: it is the distance between two positions in
the same log, measured now, and it cannot be stale. replay_lag is only honest once the replica has
confirmed the latest change.

So a read sent to the replica within about a second of a large write can miss it, and a read within a
millisecond or two of a single booking can too. The 5-second read-your-writes window is about four
times the slowest burst measured here.

`now() - pg_last_xact_replay_timestamp()` on the replica is not a lag: it is the time since the last
replayed change, so on a quiet system it grows while the replica is perfectly current.

## When a machine stops (Step 5)

- **Experiment 1 - asynchronous, as built:** `bash bin/replica.sh stop`. `GET /reservations/R133` answered
  200 with `Hotel-Read-From: primary` (the read fell back), and Nora's booking of R7 (10-12 June 2027)
  answered 201 in 0.15 s: bookings never needed the replica. `bash bin/replica.sh start` and it caught up from the slot.
- **Experiment 2 - every commit waits for the replica** (`bash bin/replica.sh sync`: `synchronous_standby_names = '*'`,
  `synchronous_commit = remote_apply`, `sync_state = sync`): Nora's booking of R8 answered 201 in 0.18 s while the
  replica ran. With the replica stopped, Ali's booking (R7, 1-3 July 2027, `curl --max-time 10`)
  got **no answer at all: `000 in 10.0 s`**. On the primary `pg_stat_activity` showed `wait_event = SyncRep`
  on the guest's INSERT (Laravel's `firstOrCreate` commits the guest first, so the very first commit hung),
  and Ali had 0 bookings. After `bash bin/replica.sh start` the commit went through: 1 booking that Ali was never told about.
  `bash bin/replica.sh async` put it back: `sync_state = async`.

One single-row commit, timed with psql's `\timing` (both servers on one machine; between two cities
every booking would also wait a network round trip):

| Setting | Time per commit |
| --- | --- |
| Do not wait for the replica | 0.8 – 1.3 ms |
| Wait until the replica has it on disk (`on`) | 1.1 – 1.6 ms |
| Wait until the replica has applied it (`remote_apply`) | 1.4 – 1.7 ms |

## Read your own writes, over real HTTP (Steps 3-4)

With replay paused (`bash bin/replica.sh pause`), Maya booked R8 for 10-12 May 2027 and got 201, R133 and the
cookie `hotel-wrote-at=1796052918835`. Straight away:

| Who reads R133 | Answer | Hotel-Read-From |
| --- | --- | --- |
| Omar (no cookie) | 404 "There is no reservation R133." | replica |
| Maya (with the cookie) | 200 | primary |
| Maya, 6 seconds later | 404 | replica |

After `bash bin/replica.sh resume` the same GET answered 200 from the replica.
