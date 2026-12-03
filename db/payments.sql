-- The payments database - since P12c the card company's: another company's system, standing in for the
-- bank that holds the guests' money. bin/payments.sh setup runs this once (and the payments service in
-- docker-compose.yml, on its first start). The amounts are in euros.

-- What each guest has on their card. Nobody may spend money they do not have; a closed card takes
-- nothing and gives nothing back.
CREATE TABLE accounts (
    guest_email text          PRIMARY KEY,
    balance     numeric(10,2) NOT NULL CHECK (balance >= 0),
    closed      boolean       NOT NULL DEFAULT false
);

-- P12b: the deposits taken with two-phase commit. Kept as history; P12c no longer writes here.
CREATE TABLE payments (
    reservation_id text          PRIMARY KEY,
    guest_email    text          NOT NULL,
    amount         numeric(10,2) NOT NULL CHECK (amount > 0)
);

-- P12c: the card company's own record - one decision per request id, in the same transaction as the money.
CREATE TABLE charges (
    request_id     text          PRIMARY KEY,
    reservation_id text          NOT NULL,
    guest_email    text          NOT NULL,
    kind           text          NOT NULL CHECK (kind IN ('charge', 'declined', 'refund', 'void')),
    amount         numeric(10,2) NOT NULL CHECK (amount >= 0)
);

INSERT INTO accounts (guest_email, balance) VALUES
    ('maya@example.com', 500),
    ('omar@example.com', 500),
    ('nora@example.com', 500),
    ('ali@example.com', 100);

-- P10's tools/burst.php books as guest1R7@example.com ... guest15R8@example.com. They get accounts too,
-- so it still books.
INSERT INTO accounts (guest_email, balance)
SELECT format('guest%s%s@example.com', night, room), 500
FROM generate_series(1, 15) AS night, unnest(ARRAY['R7', 'R8']) AS room;
