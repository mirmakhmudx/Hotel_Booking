# What two-phase commit costs

Measured with `php tools/commit_cost.php`: the same job - one row in each database - 200 times each way,
after 20 to warm up. Both databases on one PostgreSQL 16, on the Linux test machine. Re-run it on your
laptop and replace the three rows: yours will differ, the ratio will not move much.

| Run | One after the other (median) | Two-phase commit (median) | Two-phase adds |
|-----|------------------------------|---------------------------|----------------|
| 1   | 1.0 ms                       | 2.0 ms                    | 1.1 ms         |
| 2   | 0.8 ms                       | 1.7 ms                    | 0.8 ms         |
| 3   | 0.8 ms                       | 1.8 ms                    | 0.9 ms         |

Why about twice as long: one after the other writes to disk twice (two commits). Two-phase commit writes
five times - two PREPAREs, the decision row, two COMMIT PREPAREDs - and each waits for its own disk.

What the number does not show: for the whole two-phase exchange the room and the guest's money are
locked, not for a moment at the end. With the two databases in different cities, every one of those five
writes would also wait for the network.
