-- ============================================================================
-- REALISTIC SAMPLE DATA GENERATOR
-- ============================================================================
-- Generates 100K+ rows of realistic financial data using pure SQL.
-- Uses generate_series, random(), and arrays of real-world values.
-- Target: PostgreSQL 15+
-- ============================================================================

-- Ensure we start clean (idempotent)
TRUNCATE core.fraud_alerts CASCADE;
TRUNCATE core.audit_log CASCADE;
TRUNCATE core.credit_scores CASCADE;
TRUNCATE core.loan_payments CASCADE;
TRUNCATE core.loans CASCADE;
TRUNCATE core.transactions CASCADE;
TRUNCATE core.accounts CASCADE;
TRUNCATE core.employees CASCADE;
TRUNCATE core.customers CASCADE;
TRUNCATE core.branches CASCADE;

-- **************************************************************************
-- HELPER: Random selection from arrays
-- **************************************************************************

CREATE OR REPLACE FUNCTION core.random_between(low INT, high INT)
RETURNS INT LANGUAGE sql VOLATILE AS $$
    SELECT FLOOR(random() * (high - low + 1) + low)::INT;
$$;

CREATE OR REPLACE FUNCTION core.random_numeric(low NUMERIC, high NUMERIC, decimals INT DEFAULT 2)
RETURNS NUMERIC LANGUAGE sql VOLATILE AS $$
    SELECT ROUND((random() * (high - low) + low)::NUMERIC, decimals);
$$;

CREATE OR REPLACE FUNCTION core.random_date(start_date DATE, end_date DATE)
RETURNS DATE LANGUAGE sql VOLATILE AS $$
    SELECT (start_date + (random() * (end_date - start_date))::INT)::DATE;
$$;

CREATE OR REPLACE FUNCTION core.random_timestamp(start_date DATE, end_date DATE)
RETURNS TIMESTAMPTZ LANGUAGE sql VOLATILE AS $$
    SELECT start_date::TIMESTAMPTZ
        + (random() * (end_date - start_date))::INT * INTERVAL '1 day'
        + (random() * 86400)::INT * INTERVAL '1 second';
$$;


-- **************************************************************************
-- SECTION 1: BRANCHES (15 branches across the US)
-- **************************************************************************

INSERT INTO core.branches (branch_name, address, city, state, zip_code, phone, manager_id, is_active, opened_date)
VALUES
    ('Manhattan Flagship',    '350 Park Avenue',        'New York',      'NY', '10022', '2125551001', NULL, TRUE,  '2010-03-15'),
    ('Brooklyn Heights',      '120 Montague Street',    'Brooklyn',      'NY', '11201', '7185551002', NULL, TRUE,  '2012-06-01'),
    ('Downtown LA',           '633 W 5th Street',       'Los Angeles',   'CA', '90071', '2135551003', NULL, TRUE,  '2011-01-20'),
    ('Silicon Valley',        '2500 Sand Hill Road',    'Menlo Park',    'CA', '94025', '6505551004', NULL, TRUE,  '2013-09-10'),
    ('Chicago Loop',          '233 S Wacker Drive',     'Chicago',       'IL', '60606', '3125551005', NULL, TRUE,  '2010-11-01'),
    ('Miami Beach',           '1100 Lincoln Road',      'Miami Beach',   'FL', '33139', '3055551006', NULL, TRUE,  '2014-04-15'),
    ('Boston Back Bay',       '200 Clarendon Street',   'Boston',        'MA', '02116', '6175551007', NULL, TRUE,  '2011-07-22'),
    ('Seattle Waterfront',    '1001 4th Avenue',        'Seattle',       'WA', '98154', '2065551008', NULL, TRUE,  '2015-02-28'),
    ('Austin Tech',           '500 W 2nd Street',       'Austin',        'TX', '78701', '5125551009', NULL, TRUE,  '2016-08-15'),
    ('Denver Highland',       '1600 Platte Street',     'Denver',        'CO', '80202', '7205551010', NULL, TRUE,  '2017-03-01'),
    ('Atlanta Midtown',       '1075 Peachtree Street',  'Atlanta',       'GA', '30309', '4045551011', NULL, TRUE,  '2013-05-20'),
    ('Phoenix Scottsdale',    '7014 E Camelback Road',  'Scottsdale',    'AZ', '85251', '4805551012', NULL, TRUE,  '2018-01-10'),
    ('Portland Pearl',        '1120 NW Couch Street',   'Portland',      'OR', '97209', '5035551013', NULL, TRUE,  '2019-06-15'),
    ('Nashville Music Row',   '1 Music Square East',    'Nashville',     'TN', '37203', '6155551014', NULL, TRUE,  '2020-02-01'),
    ('DC Georgetown',         '3222 M Street NW',       'Washington',    'DC', '20007', '2025551015', NULL, TRUE,  '2012-09-30');


-- **************************************************************************
-- SECTION 2: EMPLOYEES (100 employees across branches)
-- **************************************************************************

WITH first_names AS (
    SELECT unnest(ARRAY[
        'James','Mary','Robert','Patricia','John','Jennifer','Michael','Linda',
        'David','Elizabeth','William','Barbara','Richard','Susan','Joseph','Jessica',
        'Thomas','Sarah','Christopher','Karen','Charles','Lisa','Daniel','Nancy',
        'Matthew','Betty','Anthony','Margaret','Mark','Sandra','Donald','Ashley',
        'Steven','Kimberly','Andrew','Emily','Paul','Donna','Joshua','Michelle',
        'Kenneth','Carol','Kevin','Amanda','Brian','Dorothy','George','Melissa',
        'Timothy','Deborah']) AS fname
),
last_names AS (
    SELECT unnest(ARRAY[
        'Smith','Johnson','Williams','Brown','Jones','Garcia','Miller','Davis',
        'Rodriguez','Martinez','Hernandez','Lopez','Gonzalez','Wilson','Anderson',
        'Thomas','Taylor','Moore','Jackson','Martin','Lee','Perez','Thompson',
        'White','Harris','Sanchez','Clark','Ramirez','Lewis','Robinson','Walker',
        'Young','Allen','King','Wright','Scott','Torres','Nguyen','Hill',
        'Flores','Green','Adams','Nelson','Baker','Hall','Rivera','Campbell',
        'Mitchell','Carter']) AS lname
),
positions AS (
    SELECT unnest(ARRAY[
        'Branch Manager','Assistant Manager','Senior Teller','Teller',
        'Loan Officer','Senior Loan Officer','Financial Advisor',
        'Customer Service Rep','Operations Analyst','Compliance Officer',
        'IT Support','Risk Analyst','Relationship Manager',
        'Credit Analyst','Branch Coordinator']) AS pos
)
INSERT INTO core.employees (first_name, last_name, email, phone, position_title, branch_id, manager_id, hire_date, salary, is_active)
SELECT
    fn.fname,
    ln.lname,
    LOWER(fn.fname || '.' || ln.lname || core.random_between(1,99)::TEXT || '@globalfinancial.com'),
    '555' || LPAD(core.random_between(1000000, 9999999)::TEXT, 7, '0'),
    (SELECT pos FROM positions ORDER BY random() LIMIT 1),
    core.random_between(1, 15),
    NULL,  -- will update managers after
    core.random_date('2010-01-01', '2023-06-01'),
    core.random_numeric(45000, 185000, 0),
    TRUE
FROM first_names fn
CROSS JOIN last_names ln
ORDER BY random()
LIMIT 100;

-- Set managers: first employee per branch is the manager
WITH branch_managers AS (
    SELECT DISTINCT ON (branch_id)
        employee_id, branch_id
    FROM core.employees
    ORDER BY branch_id, hire_date ASC
)
UPDATE core.employees e
SET manager_id = bm.employee_id
FROM branch_managers bm
WHERE e.branch_id = bm.branch_id
  AND e.employee_id != bm.employee_id;

-- Update branch manager references
UPDATE core.branches b
SET manager_id = (
    SELECT employee_id FROM core.employees e
    WHERE e.branch_id = b.branch_id AND e.manager_id IS NULL
    LIMIT 1
);


-- **************************************************************************
-- SECTION 3: CUSTOMERS (5,000 customers)
-- **************************************************************************

INSERT INTO core.customers (
    first_name, last_name, email, phone, date_of_birth,
    ssn_hash, address_line1, city, state, zip_code,
    customer_type, risk_rating, created_at
)
SELECT
    (ARRAY['James','Mary','Robert','Patricia','John','Jennifer','Michael','Linda',
           'David','Elizabeth','William','Barbara','Richard','Susan','Joseph','Jessica',
           'Thomas','Sarah','Christopher','Karen','Charles','Lisa','Daniel','Nancy',
           'Matthew','Betty','Anthony','Margaret','Mark','Sandra','Donald','Ashley',
           'Steven','Kimberly','Andrew','Emily','Paul','Donna','Joshua','Michelle',
           'Kenneth','Carol','Kevin','Amanda','Brian','Dorothy','George','Melissa',
           'Timothy','Deborah','Alex','Sophie','Ryan','Olivia','Nathan','Chloe',
           'Ethan','Mia','Mason','Ava','Logan','Isabella','Lucas','Amelia',
           'Aiden','Harper','Jackson','Evelyn','Liam','Abigail','Noah','Ella'])
        [1 + (i % 72)]                                              AS first_name,
    (ARRAY['Smith','Johnson','Williams','Brown','Jones','Garcia','Miller','Davis',
           'Rodriguez','Martinez','Hernandez','Lopez','Gonzalez','Wilson','Anderson',
           'Thomas','Taylor','Moore','Jackson','Martin','Lee','Perez','Thompson',
           'White','Harris','Sanchez','Clark','Ramirez','Lewis','Robinson','Walker',
           'Young','Allen','King','Wright','Scott','Torres','Nguyen','Hill',
           'Flores','Green','Adams','Nelson','Baker','Hall','Rivera','Campbell',
           'Mitchell','Carter','Phillips','Evans','Turner','Parker','Collins',
           'Edwards','Stewart','Morris','Murphy','Cook','Rogers','Morgan'])
        [1 + (i % 60)]                                              AS last_name,
    'customer' || i || '@' ||
        (ARRAY['gmail.com','yahoo.com','outlook.com','icloud.com','protonmail.com',
               'aol.com','hotmail.com','mail.com'])
        [1 + (i % 8)]                                              AS email,
    '1' || LPAD((2000000000 + i * 1737)::BIGINT::TEXT, 10, '0')   AS phone,
    ('1950-01-01'::DATE + (i * 7 % 20000))                         AS date_of_birth,
    encode(sha256(('SSN-' || i)::BYTEA), 'hex')                    AS ssn_hash,
    (100 + i % 9900)::TEXT || ' ' ||
        (ARRAY['Main St','Oak Ave','Elm Blvd','Maple Dr','Cedar Ln',
               'Pine Way','Birch Ct','Willow Rd','Spruce Pl','Ash Ter'])
        [1 + (i % 10)]                                             AS address_line1,
    (ARRAY['New York','Los Angeles','Chicago','Houston','Phoenix','Philadelphia',
           'San Antonio','San Diego','Dallas','San Jose','Austin','Jacksonville',
           'Fort Worth','Columbus','Charlotte','Indianapolis','San Francisco',
           'Seattle','Denver','Nashville','Portland','Memphis','Louisville',
           'Baltimore','Milwaukee','Albuquerque','Tucson','Fresno','Mesa','Atlanta'])
        [1 + (i % 30)]                                             AS city,
    (ARRAY['NY','CA','IL','TX','AZ','PA','TX','CA','TX','CA','TX','FL',
           'TX','OH','NC','IN','CA','WA','CO','TN','OR','TN','KY',
           'MD','WI','NM','AZ','CA','AZ','GA'])
        [1 + (i % 30)]                                             AS state,
    LPAD((10001 + i % 89999)::TEXT, 5, '0')                        AS zip_code,
    (ARRAY['individual','individual','individual','individual','business'])
        [1 + (i % 5)]::core.customer_type_enum                    AS customer_type,
    (ARRAY['low','low','low','medium','medium','high'])
        [1 + (i % 6)]::core.risk_rating_enum                      AS risk_rating,
    core.random_timestamp('2015-01-01', '2024-12-31')
FROM generate_series(1, 5000) AS s(i);


-- **************************************************************************
-- SECTION 4: ACCOUNTS (12,000 accounts — ~2.4 per customer)
-- **************************************************************************

INSERT INTO core.accounts (
    customer_id, account_type, account_number, branch_id,
    current_balance, interest_rate, opened_date, account_status
)
SELECT
    -- Distribute across customers: each gets 1-4 accounts
    ((i - 1) % 5000) + 1                                            AS customer_id,
    (ARRAY['checking','savings','checking','savings','money_market','cd','ira'])
        [1 + (i % 7)]::core.account_type_enum                     AS account_type,
    'ACC' || LPAD(i::TEXT, 10, '0')                                 AS account_number,
    1 + (i % 15)                                                    AS branch_id,
    core.random_numeric(100, 250000)                                AS current_balance,
    CASE (ARRAY['checking','savings','checking','savings','money_market','cd','ira'])[1 + (i % 7)]
        WHEN 'checking'     THEN core.random_numeric(0, 0.5)
        WHEN 'savings'      THEN core.random_numeric(1.5, 4.5)
        WHEN 'money_market' THEN core.random_numeric(3.0, 5.0)
        WHEN 'cd'           THEN core.random_numeric(4.0, 5.5)
        WHEN 'ira'          THEN core.random_numeric(2.0, 6.0)
        ELSE 0
    END                                                             AS interest_rate,
    core.random_date('2015-01-01', '2024-11-01')                    AS opened_date,
    (ARRAY['active','active','active','active','active','active','active',
           'active','active','dormant','frozen','closed'])
        [1 + (i % 12)]::core.account_status_enum                   AS account_status
FROM generate_series(1, 12000) AS s(i);


-- **************************************************************************
-- SECTION 5: TRANSACTIONS (100,000 transactions)
-- **************************************************************************

INSERT INTO core.transactions (
    account_id, transaction_type, amount, description,
    transaction_date, status, source_account_id
)
SELECT
    1 + (i % 12000)                                                 AS account_id,
    (ARRAY['deposit','withdrawal','deposit','transfer_in','transfer_out',
           'fee','deposit','withdrawal','interest_credit','deposit',
           'withdrawal','deposit','loan_payment','refund','deposit'])
        [1 + (i % 15)]::core.transaction_type_enum                 AS transaction_type,
    -- Realistic amount distribution: mostly small, some large
    CASE
        WHEN i % 500 = 0 THEN core.random_numeric(50000, 500000)   -- rare large
        WHEN i % 50  = 0 THEN core.random_numeric(10000, 50000)    -- occasional big
        WHEN i % 10  = 0 THEN core.random_numeric(1000, 10000)     -- medium
        ELSE core.random_numeric(5, 2000)                           -- most are small
    END                                                             AS amount,
    (ARRAY[
        'Direct deposit - payroll',
        'ATM withdrawal',
        'Online transfer',
        'Wire transfer incoming',
        'Wire transfer outgoing',
        'Monthly maintenance fee',
        'Mobile deposit',
        'POS purchase',
        'Interest payment',
        'Check deposit #' || (1000 + i % 9000)::TEXT,
        'Debit card purchase',
        'ACH deposit',
        'Loan payment - auto',
        'Refund - merchant',
        'Zelle payment received'
    ])[1 + (i % 15)]                                               AS description,
    -- Spread across 3 years with recent bias
    CASE
        WHEN i % 3 = 0 THEN core.random_timestamp('2024-01-01', '2024-12-31')
        WHEN i % 3 = 1 THEN core.random_timestamp('2023-01-01', '2023-12-31')
        ELSE core.random_timestamp('2022-01-01', '2022-12-31')
    END                                                             AS transaction_date,
    'completed'::core.transaction_status_enum                       AS status,
    -- Some transfers have source accounts
    CASE
        WHEN (ARRAY['deposit','withdrawal','deposit','transfer_in','transfer_out',
                    'fee','deposit','withdrawal','interest_credit','deposit',
                    'withdrawal','deposit','loan_payment','refund','deposit'])
                [1 + (i % 15)] IN ('transfer_in','transfer_out')
        THEN 1 + ((i + 3000) % 12000)
        ELSE NULL
    END                                                             AS source_account_id
FROM generate_series(1, 100000) AS s(i);


-- **************************************************************************
-- SECTION 6: LOANS (2,000 loans)
-- **************************************************************************

INSERT INTO core.loans (
    account_id, loan_type, principal_amount, remaining_balance,
    interest_rate, term_months, start_date, end_date,
    next_payment_date, monthly_payment, loan_status
)
SELECT
    1 + (i % 12000)                                                 AS account_id,
    (ARRAY['mortgage','auto','personal','student','business',
           'home_equity','credit_line'])
        [1 + (i % 7)]::core.loan_type_enum                        AS loan_type,
    CASE (ARRAY['mortgage','auto','personal','student','business','home_equity','credit_line'])[1 + (i % 7)]
        WHEN 'mortgage'    THEN core.random_numeric(150000, 800000)
        WHEN 'auto'        THEN core.random_numeric(15000, 65000)
        WHEN 'personal'    THEN core.random_numeric(5000, 50000)
        WHEN 'student'     THEN core.random_numeric(20000, 120000)
        WHEN 'business'    THEN core.random_numeric(50000, 500000)
        WHEN 'home_equity' THEN core.random_numeric(25000, 200000)
        ELSE core.random_numeric(10000, 100000)
    END                                                             AS principal_amount,
    -- remaining is 30-95% of principal
    NULL,  -- calculated below
    CASE (ARRAY['mortgage','auto','personal','student','business','home_equity','credit_line'])[1 + (i % 7)]
        WHEN 'mortgage'    THEN core.random_numeric(3.5, 7.5)
        WHEN 'auto'        THEN core.random_numeric(4.0, 9.0)
        WHEN 'personal'    THEN core.random_numeric(6.0, 18.0)
        WHEN 'student'     THEN core.random_numeric(3.0, 7.0)
        WHEN 'business'    THEN core.random_numeric(5.0, 12.0)
        WHEN 'home_equity' THEN core.random_numeric(4.0, 8.0)
        ELSE core.random_numeric(8.0, 22.0)
    END                                                             AS interest_rate,
    CASE (ARRAY['mortgage','auto','personal','student','business','home_equity','credit_line'])[1 + (i % 7)]
        WHEN 'mortgage'    THEN (ARRAY[180, 240, 360])[1 + (i % 3)]
        WHEN 'auto'        THEN (ARRAY[36, 48, 60, 72])[1 + (i % 4)]
        WHEN 'personal'    THEN (ARRAY[12, 24, 36, 48])[1 + (i % 4)]
        WHEN 'student'     THEN (ARRAY[120, 180, 240])[1 + (i % 3)]
        WHEN 'business'    THEN (ARRAY[60, 84, 120])[1 + (i % 3)]
        ELSE (ARRAY[36, 60, 84])[1 + (i % 3)]
    END                                                             AS term_months,
    core.random_date('2018-01-01', '2024-06-01')                    AS start_date,
    NULL,  -- calculated below
    NULL,  -- calculated below
    NULL,  -- calculated below
    (ARRAY['active','active','active','active','active','active','active',
           'paid_off','delinquent','defaulted'])
        [1 + (i % 10)]::core.loan_status_enum                     AS loan_status
FROM generate_series(1, 2000) AS s(i);

-- Update calculated loan fields
UPDATE core.loans
SET
    remaining_balance = ROUND(principal_amount * core.random_numeric(0.30, 0.95), 2),
    end_date = start_date + (term_months || ' months')::INTERVAL,
    next_payment_date = CASE
        WHEN loan_status = 'active' THEN
            GREATEST(start_date + INTERVAL '1 month', CURRENT_DATE - (core.random_between(0, 30) || ' days')::INTERVAL)
        ELSE NULL
    END,
    monthly_payment = ROUND(
        principal_amount * (interest_rate / 100.0 / 12 * POWER(1 + interest_rate / 100.0 / 12, term_months))
        / (POWER(1 + interest_rate / 100.0 / 12, term_months) - 1),
        2
    );

-- Set paid_off loans to zero balance
UPDATE core.loans
SET remaining_balance = 0
WHERE loan_status = 'paid_off';


-- **************************************************************************
-- SECTION 7: CREDIT SCORES (15,000 records — ~3 per customer)
-- **************************************************************************

INSERT INTO core.credit_scores (customer_id, credit_score, score_date, score_source)
SELECT
    1 + (i % 5000)                                                  AS customer_id,
    -- Realistic distribution: most between 650-780
    LEAST(850, GREATEST(300,
        (680 + (random() * 100 - 50) + (random() * 60 - 30))::INT
    ))                                                              AS credit_score,
    core.random_date('2022-01-01', '2024-12-31')                    AS score_date,
    (ARRAY['equifax','experian','transunion'])
        [1 + (i % 3)]                                              AS score_source
FROM generate_series(1, 15000) AS s(i);


-- **************************************************************************
-- SECTION 8: INVESTMENT PORTFOLIOS & VALUATIONS
-- **************************************************************************

-- Create investment_portfolios table if not in schema
CREATE TABLE IF NOT EXISTS core.investment_portfolios (
    portfolio_id    SERIAL PRIMARY KEY,
    customer_id     INT NOT NULL REFERENCES core.customers(customer_id),
    portfolio_name  TEXT NOT NULL,
    strategy        TEXT NOT NULL,
    inception_date  DATE NOT NULL,
    target_allocation JSONB
);

CREATE TABLE IF NOT EXISTS core.investment_valuations (
    valuation_id   SERIAL PRIMARY KEY,
    portfolio_id   INT NOT NULL REFERENCES core.investment_portfolios(portfolio_id),
    valuation_date DATE NOT NULL,
    total_value    NUMERIC(15,2) NOT NULL,
    daily_return   NUMERIC(10,6)
);

INSERT INTO core.investment_portfolios (customer_id, portfolio_name, strategy, inception_date, target_allocation)
SELECT
    1 + (i % 5000),
    (ARRAY['Growth Portfolio','Conservative Income','Balanced Fund','Aggressive Growth',
           'Retirement 2040','Retirement 2050','ESG Sustainable','Tech Focus',
           'Dividend Aristocrats','Global Diversified'])[1 + (i % 10)],
    (ARRAY['growth','income','balanced','aggressive','target_date',
           'target_date','esg','sector','income','global'])[1 + (i % 10)],
    core.random_date('2019-01-01', '2023-12-31'),
    jsonb_build_object('stocks', 40 + (i % 40), 'bonds', 20 + (i % 20), 'cash', 5 + (i % 10))
FROM generate_series(1, 500) AS s(i);

-- Daily valuations for last 2 years (simplified)
INSERT INTO core.investment_valuations (portfolio_id, valuation_date, total_value)
SELECT
    p.portfolio_id,
    d.dt::DATE,
    -- Simulate random walk: base value + accumulated random returns
    ROUND(
        50000 + (p.portfolio_id * 1000) + (random() * 20000 - 10000) +
        (d.dt - '2023-01-01'::DATE) * (random() * 20 - 5),
        2
    )
FROM core.investment_portfolios p
CROSS JOIN generate_series('2023-01-01'::DATE, '2024-12-31'::DATE, '7 days'::INTERVAL) d(dt)
WHERE p.portfolio_id <= 50;  -- detailed valuations for 50 portfolios


-- **************************************************************************
-- SECTION 9: VERIFY DATA COUNTS
-- **************************************************************************

DO $$
DECLARE
    v_count BIGINT;
    v_total BIGINT := 0;
BEGIN
    SELECT COUNT(*) INTO v_count FROM core.branches;       RAISE NOTICE 'Branches:       %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.employees;      RAISE NOTICE 'Employees:      %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.customers;      RAISE NOTICE 'Customers:      %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.accounts;       RAISE NOTICE 'Accounts:       %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.transactions;   RAISE NOTICE 'Transactions:   %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.loans;          RAISE NOTICE 'Loans:          %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.credit_scores;  RAISE NOTICE 'Credit Scores:  %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.investment_portfolios; RAISE NOTICE 'Portfolios:     %', v_count; v_total := v_total + v_count;
    SELECT COUNT(*) INTO v_count FROM core.investment_valuations; RAISE NOTICE 'Valuations:     %', v_count; v_total := v_total + v_count;
    RAISE NOTICE '════════════════════════════';
    RAISE NOTICE 'TOTAL ROWS:     %', v_total;
END $$;


-- ============================================================================
-- DATA SUMMARY
-- ============================================================================
-- Branches:          15
-- Employees:        100
-- Customers:      5,000
-- Accounts:      12,000
-- Transactions: 100,000
-- Loans:          2,000
-- Credit Scores: 15,000
-- Portfolios:       500
-- Valuations:    ~5,200
-- ─────────────────────
-- TOTAL:       ~139,815 rows
-- ============================================================================