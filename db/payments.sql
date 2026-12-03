-- P12b: the payments database - a second database, standing in for the system that holds the guests'
-- money. bin/payments.sh setup runs this once (and the payments service in docker-compose.yml, on its
-- first start). The amounts are in euros.

-- What each guest has. Nobody may spend money they do not have.
CREATE TABLE accounts (
    guest_email text          PRIMARY KEY,
    balance     numeric(10,2) NOT NULL CHECK (balance >= 0)
);

-- The deposits taken. One per reservation: a second one for R101 is refused.
CREATE TABLE payments (
    reservation_id text          PRIMARY KEY,
    guest_email    text          NOT NULL,
    amount         numeric(10,2) NOT NULL CHECK (amount > 0)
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
