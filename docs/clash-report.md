# A clash, reported

Measured on the MacBook, on Omar's booking R145 (R8, 10-12 May 2029):

| Edit | Based on | Stored then | Answer |
|---|---|---|---|
| The guest's phone: late checkout (`maya-late-checkout.json`) | {} | {} | 200, version {"A":1} |
| The guest's phone: early check-in (`maya-early-check-in.json`) | {} | {"A":1} | 409 VersionStale: older |
| The tablet: extra bed (`front-desk-extra-bed.json`) | {"B":1} | {"A":1} | 409 EditClash: kept both |

`GET /reservations/R145` still says `"specialRequest":"late checkout","version":{"A":1}`; the clashes table holds
both requests for the front desk: `R145 | late checkout | {"A": 1} | extra bed | {"B": 1}`.

With a timestamp instead, the tablet's clock - 200 ms fast - would have won, and the late checkout would have
disappeared without an error or a log line:

| Edit | Stamped | Kept |
|---|---|---|
| The guest's late checkout, machine A | 10:00:00.04 (A's clock is right) | late checkout |
| The tablet's extra bed, machine B | 10:00:00.20 (B's clock runs 200 ms fast) | extra bed |
| Last write wins keeps | the larger stamp: .20 | "extra bed" - and "late checkout" is gone |
