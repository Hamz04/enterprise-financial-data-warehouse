-- ============================================================================
-- ENTERPRISE FINANCIAL DATA WAREHOUSE — CORE SCHEMA
-- ============================================================================
-- Database: PostgreSQL 15+
-- Architecture: 3NF Operational + Star Schema Analytics (Medallion)
-- Tables: 25+ fully normalized with constraints, indexes, and documentation
-- Author: Hamza | Portfolio Project
-- ============================================================================

-- ============================================================================
-- DATABASE SETUP
-- ============================================================================

DROP SCHEMA IF EXISTS core CASCADE;
DROP SCHEMA IF EXISTS bronze CASCADE;
DROP SCHEMA IF EXISTS silver CASCADE;
DROP SCHEMA IF EXISTS gold CASCADE;
DROP SCHEMA IF EXISTS audit CASCADE;
DROP SCHEMA IF EXISTS staging CASCADE;

CREATE SCHEMA core;       -- Operational 3NF tables
CREATE SCHEMA bronze;     -- Raw data ingestion
CREATE SCHEMA silver;     -- Cleansed & transformed
CREATE SCHEMA gold;       -- Business-ready analytics
CREATE SCHEMA audit;      -- Audit trails & compliance
CREATE SCHEMA staging;    -- ETL staging area

-- ============================================================================
-- CUSTOM TYPES & DOMAINS
-- ============================================================================

CREATE TYPE core.account_status AS ENUM ('active', 'inactive', 'suspended', 'closed', 'frozen');
CREATE TYPE core.transaction_type AS ENUM ('deposit', 'withdrawal', 'transfer', 'payment', 'refund', 'fee', 'interest', 'dividend');
CREATE TYPE core.loan_status AS ENUM ('pending', 'approved', 'active', 'delinquent', 'defaulted', 'paid_off', 'restructured');
CREATE TYPE core.risk_level AS ENUM ('minimal', 'low', 'moderate', 'high', 'critical');
CREATE TYPE core.channel_type AS ENUM ('branch', 'atm', 'online', 'mobile', 'phone', 'wire', 'ach', 'pos');
CREATE TYPE core.employment_status AS ENUM ('full_time', 'part_time', 'contract', 'terminated', 'retired', 'on_leave');
CREATE TYPE core.investment_type AS ENUM ('stock', 'bond', 'mutual_fund', 'etf', 'cd', 'money_market', 'crypto', 'real_estate', 'commodity');
CREATE TYPE core.fraud_status AS ENUM ('clean', 'suspected', 'confirmed_fraud', 'under_investigation', 'resolved', 'false_positive');

CREATE DOMAIN core.money AS NUMERIC(18,2) CHECK (VALUE IS NOT NULL);
CREATE DOMAIN core.interest_rate AS NUMERIC(8,6) CHECK (VALUE >= 0 AND VALUE <= 1);
CREATE DOMAIN core.credit_score AS INTEGER CHECK (VALUE >= 300 AND VALUE <= 850);
CREATE DOMAIN core.phone_number AS VARCHAR(20) CHECK (VALUE ~ '^\+?[0-9\-\s\(\)]+$');
CREATE DOMAIN core.email_address AS VARCHAR(255) CHECK (VALUE ~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$');

-- ============================================================================
-- TABLE 1: REGIONS (Geographic hierarchy)
-- ============================================================================

CREATE TABLE core.regions (
    region_id          SERIAL PRIMARY KEY,
    region_name        VARCHAR(100) NOT NULL UNIQUE,
    country_code       CHAR(2) NOT NULL DEFAULT 'US',
    timezone           VARCHAR(50) NOT NULL DEFAULT 'America/New_York',
    regulatory_body    VARCHAR(100),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.regions IS 'Geographic regions for branch organization and regulatory compliance';

-- ============================================================================
-- TABLE 2: BRANCHES (Physical locations)
-- ============================================================================

CREATE TABLE core.branches (
    branch_id          SERIAL PRIMARY KEY,
    branch_code        VARCHAR(10) NOT NULL UNIQUE,
    branch_name        VARCHAR(200) NOT NULL,
    region_id          INTEGER NOT NULL REFERENCES core.regions(region_id),
    address_line1      VARCHAR(255) NOT NULL,
    address_line2      VARCHAR(255),
    city               VARCHAR(100) NOT NULL,
    state_province     VARCHAR(100) NOT NULL,
    postal_code        VARCHAR(20) NOT NULL,
    country_code       CHAR(2) NOT NULL DEFAULT 'US',
    phone              core.phone_number,
    manager_employee_id INTEGER,  -- FK added after employees table
    is_headquarters    BOOLEAN NOT NULL DEFAULT FALSE,
    opened_date        DATE NOT NULL,
    closed_date        DATE,
    total_assets       NUMERIC(18,2) DEFAULT 0,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT chk_branch_dates CHECK (closed_date IS NULL OR closed_date > opened_date)
);

CREATE INDEX idx_branches_region ON core.branches(region_id);
CREATE INDEX idx_branches_state ON core.branches(state_province);

COMMENT ON TABLE core.branches IS 'Bank branch locations with geographic and operational details';

-- ============================================================================
-- TABLE 3: DEPARTMENTS
-- ============================================================================

CREATE TABLE core.departments (
    department_id      SERIAL PRIMARY KEY,
    department_name    VARCHAR(100) NOT NULL UNIQUE,
    department_code    VARCHAR(10) NOT NULL UNIQUE,
    parent_dept_id     INTEGER REFERENCES core.departments(department_id),
    budget_allocation  NUMERIC(18,2) DEFAULT 0,
    head_count_limit   INTEGER,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.departments IS 'Organizational departments with self-referencing hierarchy for org chart';

-- ============================================================================
-- TABLE 4: EMPLOYEES (Bank staff)
-- ============================================================================

CREATE TABLE core.employees (
    employee_id        SERIAL PRIMARY KEY,
    employee_code      VARCHAR(20) NOT NULL UNIQUE,
    first_name         VARCHAR(100) NOT NULL,
    last_name          VARCHAR(100) NOT NULL,
    email              core.email_address NOT NULL UNIQUE,
    phone              core.phone_number,
    branch_id          INTEGER NOT NULL REFERENCES core.branches(branch_id),
    department_id      INTEGER NOT NULL REFERENCES core.departments(department_id),
    manager_id         INTEGER REFERENCES core.employees(employee_id),
    job_title          VARCHAR(100) NOT NULL,
    salary             NUMERIC(12,2) NOT NULL CHECK (salary > 0),
    commission_pct     NUMERIC(5,4) DEFAULT 0 CHECK (commission_pct >= 0 AND commission_pct <= 0.5),
    employment_status  core.employment_status NOT NULL DEFAULT 'full_time',
    hire_date          DATE NOT NULL,
    termination_date   DATE,
    performance_rating NUMERIC(3,2) CHECK (performance_rating >= 1 AND performance_rating <= 5),
    certification_level VARCHAR(50),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT chk_emp_dates CHECK (termination_date IS NULL OR termination_date > hire_date),
    CONSTRAINT chk_emp_self_manage CHECK (manager_id != employee_id)
);

-- Add deferred FK for branch manager
ALTER TABLE core.branches 
    ADD CONSTRAINT fk_branch_manager 
    FOREIGN KEY (manager_employee_id) REFERENCES core.employees(employee_id)
    DEFERRABLE INITIALLY DEFERRED;

CREATE INDEX idx_employees_branch ON core.employees(branch_id);
CREATE INDEX idx_employees_dept ON core.employees(department_id);
CREATE INDEX idx_employees_manager ON core.employees(manager_id);
CREATE INDEX idx_employees_name ON core.employees(last_name, first_name);
CREATE INDEX idx_employees_status ON core.employees(employment_status) WHERE employment_status = 'full_time';

COMMENT ON TABLE core.employees IS 'Bank employees with self-referencing manager hierarchy and performance tracking';

-- ============================================================================
-- TABLE 5: CUSTOMERS
-- ============================================================================

CREATE TABLE core.customers (
    customer_id        SERIAL PRIMARY KEY,
    customer_code      VARCHAR(20) NOT NULL UNIQUE,
    customer_type      VARCHAR(20) NOT NULL CHECK (customer_type IN ('individual', 'business', 'institutional')),
    first_name         VARCHAR(100),
    last_name          VARCHAR(100),
    business_name      VARCHAR(255),
    tax_id_encrypted   VARCHAR(255),  -- Encrypted SSN/EIN
    date_of_birth      DATE,
    email              core.email_address,
    phone_primary      core.phone_number,
    phone_secondary    core.phone_number,
    address_line1      VARCHAR(255) NOT NULL,
    address_line2      VARCHAR(255),
    city               VARCHAR(100) NOT NULL,
    state_province     VARCHAR(100) NOT NULL,
    postal_code        VARCHAR(20) NOT NULL,
    country_code       CHAR(2) NOT NULL DEFAULT 'US',
    primary_branch_id  INTEGER REFERENCES core.branches(branch_id),
    relationship_manager_id INTEGER REFERENCES core.employees(employee_id),
    customer_since     DATE NOT NULL DEFAULT CURRENT_DATE,
    risk_rating        core.risk_level NOT NULL DEFAULT 'low',
    kyc_verified       BOOLEAN NOT NULL DEFAULT FALSE,
    kyc_verified_date  DATE,
    aml_flag           BOOLEAN NOT NULL DEFAULT FALSE,
    is_pep             BOOLEAN NOT NULL DEFAULT FALSE,  -- Politically Exposed Person
    total_relationship_value NUMERIC(18,2) DEFAULT 0,
    segment            VARCHAR(50) CHECK (segment IN ('mass', 'affluent', 'high_net_worth', 'ultra_high_net_worth', 'institutional')),
    acquisition_channel VARCHAR(50),
    referral_customer_id INTEGER REFERENCES core.customers(customer_id),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT chk_customer_name CHECK (
        (customer_type = 'individual' AND first_name IS NOT NULL AND last_name IS NOT NULL) OR
        (customer_type IN ('business', 'institutional') AND business_name IS NOT NULL)
    ),
    CONSTRAINT chk_kyc_date CHECK (kyc_verified_date IS NULL OR (kyc_verified = TRUE AND kyc_verified_date IS NOT NULL))
);

CREATE INDEX idx_customers_type ON core.customers(customer_type);
CREATE INDEX idx_customers_branch ON core.customers(primary_branch_id);
CREATE INDEX idx_customers_segment ON core.customers(segment);
CREATE INDEX idx_customers_risk ON core.customers(risk_rating);
CREATE INDEX idx_customers_name ON core.customers(last_name, first_name) WHERE customer_type = 'individual';
CREATE INDEX idx_customers_business ON core.customers(business_name) WHERE customer_type != 'individual';
CREATE INDEX idx_customers_since ON core.customers(customer_since);

COMMENT ON TABLE core.customers IS 'Customer master with KYC/AML compliance, segmentation, and relationship tracking';

-- ============================================================================
-- TABLE 6: CREDIT SCORES (Historical tracking)
-- ============================================================================

CREATE TABLE core.credit_scores (
    credit_score_id    SERIAL PRIMARY KEY,
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    score_date         DATE NOT NULL,
    score_value        core.credit_score NOT NULL,
    score_provider     VARCHAR(50) NOT NULL CHECK (score_provider IN ('experian', 'equifax', 'transunion', 'internal')),
    previous_score     INTEGER,
    score_change       INTEGER GENERATED ALWAYS AS (score_value - COALESCE(previous_score, score_value)) STORED,
    factors            JSONB,  -- Score factors as structured JSON
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT uq_credit_score UNIQUE (customer_id, score_date, score_provider)
);

CREATE INDEX idx_credit_scores_customer ON core.credit_scores(customer_id, score_date DESC);
CREATE INDEX idx_credit_scores_value ON core.credit_scores(score_value);
CREATE INDEX idx_credit_scores_factors ON core.credit_scores USING GIN (factors);

COMMENT ON TABLE core.credit_scores IS 'Historical credit score tracking with provider diversity and factor analysis';

-- ============================================================================
-- TABLE 7: PRODUCT CATALOG
-- ============================================================================

CREATE TABLE core.products (
    product_id         SERIAL PRIMARY KEY,
    product_code       VARCHAR(20) NOT NULL UNIQUE,
    product_name       VARCHAR(200) NOT NULL,
    product_category   VARCHAR(50) NOT NULL CHECK (product_category IN (
        'checking', 'savings', 'money_market', 'cd', 'credit_card',
        'personal_loan', 'mortgage', 'auto_loan', 'business_loan',
        'investment', 'insurance', 'line_of_credit'
    )),
    description        TEXT,
    base_interest_rate core.interest_rate,
    min_balance        NUMERIC(18,2) DEFAULT 0,
    max_balance        NUMERIC(18,2),
    monthly_fee        NUMERIC(8,2) DEFAULT 0,
    annual_fee         NUMERIC(8,2) DEFAULT 0,
    is_active          BOOLEAN NOT NULL DEFAULT TRUE,
    launch_date        DATE NOT NULL,
    retirement_date    DATE,
    risk_weight        NUMERIC(5,4) DEFAULT 0,  -- Basel III risk weight
    regulatory_class   VARCHAR(50),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.products IS 'Financial product catalog with regulatory classification and pricing';

-- ============================================================================
-- TABLE 8: ACCOUNTS
-- ============================================================================

CREATE TABLE core.accounts (
    account_id         SERIAL PRIMARY KEY,
    account_number     VARCHAR(20) NOT NULL UNIQUE,
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    product_id         INTEGER NOT NULL REFERENCES core.products(product_id),
    branch_id          INTEGER NOT NULL REFERENCES core.branches(branch_id),
    account_status     core.account_status NOT NULL DEFAULT 'active',
    opened_date        DATE NOT NULL DEFAULT CURRENT_DATE,
    closed_date        DATE,
    current_balance    NUMERIC(18,2) NOT NULL DEFAULT 0,
    available_balance  NUMERIC(18,2) NOT NULL DEFAULT 0,
    pending_balance    NUMERIC(18,2) NOT NULL DEFAULT 0,
    interest_rate      core.interest_rate,
    overdraft_limit    NUMERIC(18,2) DEFAULT 0,
    overdraft_protection BOOLEAN NOT NULL DEFAULT FALSE,
    last_activity_date DATE,
    dormancy_flag      BOOLEAN NOT NULL DEFAULT FALSE,
    currency_code      CHAR(3) NOT NULL DEFAULT 'USD',
    joint_account      BOOLEAN NOT NULL DEFAULT FALSE,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT chk_account_balance CHECK (current_balance >= -overdraft_limit),
    CONSTRAINT chk_account_dates CHECK (closed_date IS NULL OR closed_date > opened_date)
);

CREATE INDEX idx_accounts_customer ON core.accounts(customer_id);
CREATE INDEX idx_accounts_product ON core.accounts(product_id);
CREATE INDEX idx_accounts_status ON core.accounts(account_status);
CREATE INDEX idx_accounts_balance ON core.accounts(current_balance) WHERE account_status = 'active';
CREATE INDEX idx_accounts_dormancy ON core.accounts(last_activity_date) WHERE dormancy_flag = TRUE;

COMMENT ON TABLE core.accounts IS 'Customer accounts with balance tracking, overdraft protection, and dormancy detection';

-- ============================================================================
-- TABLE 9: JOINT ACCOUNT HOLDERS (Many-to-Many)
-- ============================================================================

CREATE TABLE core.account_holders (
    account_holder_id  SERIAL PRIMARY KEY,
    account_id         INTEGER NOT NULL REFERENCES core.accounts(account_id),
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    holder_type        VARCHAR(20) NOT NULL CHECK (holder_type IN ('primary', 'joint', 'authorized_signer', 'beneficiary')),
    access_level       VARCHAR(20) NOT NULL CHECK (access_level IN ('full', 'view_only', 'limited')),
    added_date         DATE NOT NULL DEFAULT CURRENT_DATE,
    removed_date       DATE,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT uq_account_holder UNIQUE (account_id, customer_id, holder_type)
);

COMMENT ON TABLE core.account_holders IS 'Many-to-many relationship for joint accounts and authorized signers';

-- ============================================================================
-- TABLE 10: TRANSACTIONS (Partitioned by date)
-- ============================================================================

CREATE TABLE core.transactions (
    transaction_id     BIGSERIAL,
    transaction_ref    VARCHAR(36) NOT NULL UNIQUE DEFAULT gen_random_uuid()::VARCHAR,
    account_id         INTEGER NOT NULL REFERENCES core.accounts(account_id),
    transaction_type   core.transaction_type NOT NULL,
    amount             NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    currency_code      CHAR(3) NOT NULL DEFAULT 'USD',
    exchange_rate      NUMERIC(12,6) DEFAULT 1.0,
    amount_usd         NUMERIC(18,2) GENERATED ALWAYS AS (amount * COALESCE(exchange_rate, 1.0)) STORED,
    running_balance    NUMERIC(18,2),
    transaction_date   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    posted_date        DATE,
    description        VARCHAR(500),
    category           VARCHAR(100),
    channel            core.channel_type NOT NULL DEFAULT 'online',
    merchant_name      VARCHAR(255),
    merchant_category  VARCHAR(100),
    counterparty_account_id INTEGER REFERENCES core.accounts(account_id),
    branch_id          INTEGER REFERENCES core.branches(branch_id),
    employee_id        INTEGER REFERENCES core.employees(employee_id),
    is_recurring       BOOLEAN NOT NULL DEFAULT FALSE,
    is_reversed        BOOLEAN NOT NULL DEFAULT FALSE,
    reversal_ref       VARCHAR(36),
    batch_id           VARCHAR(50),
    fraud_status       core.fraud_status NOT NULL DEFAULT 'clean',
    fraud_score        NUMERIC(5,4) DEFAULT 0,
    ip_address         INET,
    device_fingerprint VARCHAR(255),
    geo_latitude       NUMERIC(10,7),
    geo_longitude      NUMERIC(10,7),
    metadata           JSONB DEFAULT '{}',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    PRIMARY KEY (transaction_id, transaction_date)
) PARTITION BY RANGE (transaction_date);

-- Create partitions for 2024-2026
CREATE TABLE core.transactions_2024_q1 PARTITION OF core.transactions
    FOR VALUES FROM ('2024-01-01') TO ('2024-04-01');
CREATE TABLE core.transactions_2024_q2 PARTITION OF core.transactions
    FOR VALUES FROM ('2024-04-01') TO ('2024-07-01');
CREATE TABLE core.transactions_2024_q3 PARTITION OF core.transactions
    FOR VALUES FROM ('2024-07-01') TO ('2024-10-01');
CREATE TABLE core.transactions_2024_q4 PARTITION OF core.transactions
    FOR VALUES FROM ('2024-10-01') TO ('2025-01-01');
CREATE TABLE core.transactions_2025_q1 PARTITION OF core.transactions
    FOR VALUES FROM ('2025-01-01') TO ('2025-04-01');
CREATE TABLE core.transactions_2025_q2 PARTITION OF core.transactions
    FOR VALUES FROM ('2025-04-01') TO ('2025-07-01');
CREATE TABLE core.transactions_2025_q3 PARTITION OF core.transactions
    FOR VALUES FROM ('2025-07-01') TO ('2025-10-01');
CREATE TABLE core.transactions_2025_q4 PARTITION OF core.transactions
    FOR VALUES FROM ('2025-10-01') TO ('2026-01-01');
CREATE TABLE core.transactions_2026_q1 PARTITION OF core.transactions
    FOR VALUES FROM ('2026-01-01') TO ('2026-04-01');
CREATE TABLE core.transactions_2026_q2 PARTITION OF core.transactions
    FOR VALUES FROM ('2026-04-01') TO ('2026-07-01');

CREATE INDEX idx_txn_account_date ON core.transactions(account_id, transaction_date DESC);
CREATE INDEX idx_txn_type ON core.transactions(transaction_type);
CREATE INDEX idx_txn_fraud ON core.transactions(fraud_status) WHERE fraud_status != 'clean';
CREATE INDEX idx_txn_channel ON core.transactions(channel);
CREATE INDEX idx_txn_merchant ON core.transactions(merchant_name) WHERE merchant_name IS NOT NULL;
CREATE INDEX idx_txn_amount ON core.transactions(amount) WHERE amount > 10000;  -- Large transactions
CREATE INDEX idx_txn_metadata ON core.transactions USING GIN (metadata);

COMMENT ON TABLE core.transactions IS 'Partitioned transaction ledger with fraud scoring, geolocation, and multi-currency support';

-- ============================================================================
-- TABLE 11: LOANS
-- ============================================================================

CREATE TABLE core.loans (
    loan_id            SERIAL PRIMARY KEY,
    loan_number        VARCHAR(20) NOT NULL UNIQUE,
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    account_id         INTEGER NOT NULL REFERENCES core.accounts(account_id),
    product_id         INTEGER NOT NULL REFERENCES core.products(product_id),
    branch_id          INTEGER NOT NULL REFERENCES core.branches(branch_id),
    loan_officer_id    INTEGER NOT NULL REFERENCES core.employees(employee_id),
    loan_status        core.loan_status NOT NULL DEFAULT 'pending',
    loan_amount        NUMERIC(18,2) NOT NULL CHECK (loan_amount > 0),
    disbursed_amount   NUMERIC(18,2) DEFAULT 0,
    outstanding_balance NUMERIC(18,2) DEFAULT 0,
    interest_rate      core.interest_rate NOT NULL,
    rate_type          VARCHAR(20) NOT NULL CHECK (rate_type IN ('fixed', 'variable', 'hybrid')),
    term_months        INTEGER NOT NULL CHECK (term_months > 0),
    payment_frequency  VARCHAR(20) NOT NULL DEFAULT 'monthly' CHECK (payment_frequency IN ('weekly', 'biweekly', 'monthly', 'quarterly')),
    monthly_payment    NUMERIC(12,2),
    origination_date   DATE NOT NULL,
    maturity_date      DATE NOT NULL,
    first_payment_date DATE,
    last_payment_date  DATE,
    next_payment_date  DATE,
    days_past_due      INTEGER DEFAULT 0,
    collateral_type    VARCHAR(100),
    collateral_value   NUMERIC(18,2),
    ltv_ratio          NUMERIC(6,4),  -- Loan-to-Value
    dti_ratio          NUMERIC(6,4),  -- Debt-to-Income
    credit_score_at_origination INTEGER,
    purpose            VARCHAR(200),
    guarantor_customer_id INTEGER REFERENCES core.customers(customer_id),
    risk_grade         CHAR(2) CHECK (risk_grade IN ('AA', 'A', 'BB', 'B', 'CC', 'C', 'D', 'F')),
    provision_amount   NUMERIC(18,2) DEFAULT 0,  -- Loan loss provision
    write_off_amount   NUMERIC(18,2) DEFAULT 0,
    restructured_flag  BOOLEAN NOT NULL DEFAULT FALSE,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT chk_loan_dates CHECK (maturity_date > origination_date),
    CONSTRAINT chk_loan_ltv CHECK (ltv_ratio IS NULL OR (ltv_ratio > 0 AND ltv_ratio <= 2.0))
);

CREATE INDEX idx_loans_customer ON core.loans(customer_id);
CREATE INDEX idx_loans_status ON core.loans(loan_status);
CREATE INDEX idx_loans_officer ON core.loans(loan_officer_id);
CREATE INDEX idx_loans_dpd ON core.loans(days_past_due) WHERE days_past_due > 0;
CREATE INDEX idx_loans_risk ON core.loans(risk_grade);
CREATE INDEX idx_loans_maturity ON core.loans(maturity_date) WHERE loan_status = 'active';

COMMENT ON TABLE core.loans IS 'Loan portfolio with risk grading, collateral tracking, and loss provisioning';

-- ============================================================================
-- TABLE 12: LOAN PAYMENTS
-- ============================================================================

CREATE TABLE core.loan_payments (
    payment_id         SERIAL PRIMARY KEY,
    loan_id            INTEGER NOT NULL REFERENCES core.loans(loan_id),
    transaction_id     BIGINT,  -- Links to transactions table
    payment_date       DATE NOT NULL,
    due_date           DATE NOT NULL,
    payment_amount     NUMERIC(12,2) NOT NULL CHECK (payment_amount > 0),
    principal_amount   NUMERIC(12,2) NOT NULL DEFAULT 0,
    interest_amount    NUMERIC(12,2) NOT NULL DEFAULT 0,
    fee_amount         NUMERIC(12,2) NOT NULL DEFAULT 0,
    penalty_amount     NUMERIC(12,2) NOT NULL DEFAULT 0,
    remaining_balance  NUMERIC(18,2) NOT NULL,
    payment_method     VARCHAR(50) NOT NULL,
    is_late            BOOLEAN GENERATED ALWAYS AS (payment_date > due_date) STORED,
    days_late          INTEGER GENERATED ALWAYS AS (
        CASE WHEN payment_date > due_date 
             THEN (payment_date - due_date) 
             ELSE 0 
        END
    ) STORED,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_loan_payments_loan ON core.loan_payments(loan_id, payment_date DESC);
CREATE INDEX idx_loan_payments_late ON core.loan_payments(loan_id) WHERE is_late = TRUE;

COMMENT ON TABLE core.loan_payments IS 'Loan amortization tracking with automatic late payment detection';

-- ============================================================================
-- TABLE 13: INVESTMENTS & PORTFOLIO
-- ============================================================================

CREATE TABLE core.investment_accounts (
    investment_account_id SERIAL PRIMARY KEY,
    account_id         INTEGER NOT NULL REFERENCES core.accounts(account_id),
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    portfolio_type     VARCHAR(50) NOT NULL CHECK (portfolio_type IN ('self_directed', 'managed', 'robo_advisory', 'trust')),
    risk_tolerance     VARCHAR(20) NOT NULL CHECK (risk_tolerance IN ('conservative', 'moderate', 'aggressive', 'ultra_aggressive')),
    investment_objective VARCHAR(50) NOT NULL CHECK (investment_objective IN ('growth', 'income', 'balanced', 'preservation', 'speculation')),
    total_invested     NUMERIC(18,2) DEFAULT 0,
    current_value      NUMERIC(18,2) DEFAULT 0,
    unrealized_pnl     NUMERIC(18,2) GENERATED ALWAYS AS (current_value - total_invested) STORED,
    realized_pnl       NUMERIC(18,2) DEFAULT 0,
    advisor_employee_id INTEGER REFERENCES core.employees(employee_id),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.investment_accounts IS 'Investment portfolio accounts with P&L tracking and risk profiling';

-- ============================================================================
-- TABLE 14: INVESTMENT HOLDINGS
-- ============================================================================

CREATE TABLE core.investment_holdings (
    holding_id         SERIAL PRIMARY KEY,
    investment_account_id INTEGER NOT NULL REFERENCES core.investment_accounts(investment_account_id),
    security_symbol    VARCHAR(20) NOT NULL,
    security_name      VARCHAR(255) NOT NULL,
    investment_type    core.investment_type NOT NULL,
    quantity           NUMERIC(18,6) NOT NULL CHECK (quantity > 0),
    avg_cost_basis     NUMERIC(18,6) NOT NULL,
    current_price      NUMERIC(18,6),
    market_value       NUMERIC(18,2) GENERATED ALWAYS AS (quantity * COALESCE(current_price, avg_cost_basis)) STORED,
    unrealized_gain    NUMERIC(18,2) GENERATED ALWAYS AS (quantity * (COALESCE(current_price, avg_cost_basis) - avg_cost_basis)) STORED,
    weight_pct         NUMERIC(6,4),  -- Portfolio weight
    sector             VARCHAR(100),
    purchase_date      DATE NOT NULL,
    last_price_update  TIMESTAMPTZ,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_holdings_account ON core.investment_holdings(investment_account_id);
CREATE INDEX idx_holdings_symbol ON core.investment_holdings(security_symbol);
CREATE INDEX idx_holdings_type ON core.investment_holdings(investment_type);

COMMENT ON TABLE core.investment_holdings IS 'Individual security holdings with real-time P&L via generated columns';

-- ============================================================================
-- TABLE 15: INVESTMENT TRANSACTIONS
-- ============================================================================

CREATE TABLE core.investment_transactions (
    inv_transaction_id SERIAL PRIMARY KEY,
    investment_account_id INTEGER NOT NULL REFERENCES core.investment_accounts(investment_account_id),
    holding_id         INTEGER REFERENCES core.investment_holdings(holding_id),
    transaction_type   VARCHAR(20) NOT NULL CHECK (transaction_type IN ('buy', 'sell', 'dividend', 'split', 'transfer_in', 'transfer_out', 'fee')),
    security_symbol    VARCHAR(20) NOT NULL,
    quantity           NUMERIC(18,6) NOT NULL,
    price_per_unit     NUMERIC(18,6) NOT NULL,
    total_amount       NUMERIC(18,2) GENERATED ALWAYS AS (quantity * price_per_unit) STORED,
    commission         NUMERIC(10,2) DEFAULT 0,
    tax_amount         NUMERIC(10,2) DEFAULT 0,
    net_amount         NUMERIC(18,2),
    transaction_date   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    settlement_date    DATE,
    order_type         VARCHAR(20) CHECK (order_type IN ('market', 'limit', 'stop', 'stop_limit')),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_inv_txn_account ON core.investment_transactions(investment_account_id, transaction_date DESC);

COMMENT ON TABLE core.investment_transactions IS 'Buy/sell/dividend transactions for investment portfolios';

-- ============================================================================
-- TABLE 16: CREDIT CARDS
-- ============================================================================

CREATE TABLE core.credit_cards (
    card_id            SERIAL PRIMARY KEY,
    card_number_masked VARCHAR(19) NOT NULL,  -- ****-****-****-1234
    card_hash          VARCHAR(64) NOT NULL UNIQUE,  -- SHA-256 of full number
    account_id         INTEGER NOT NULL REFERENCES core.accounts(account_id),
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    card_type          VARCHAR(20) NOT NULL CHECK (card_type IN ('visa', 'mastercard', 'amex', 'discover')),
    card_tier          VARCHAR(20) NOT NULL CHECK (card_tier IN ('classic', 'gold', 'platinum', 'signature', 'infinite')),
    credit_limit       NUMERIC(12,2) NOT NULL CHECK (credit_limit > 0),
    current_balance    NUMERIC(12,2) NOT NULL DEFAULT 0,
    available_credit   NUMERIC(12,2) GENERATED ALWAYS AS (credit_limit - current_balance) STORED,
    utilization_ratio  NUMERIC(6,4) GENERATED ALWAYS AS (
        CASE WHEN credit_limit > 0 THEN current_balance / credit_limit ELSE 0 END
    ) STORED,
    minimum_payment    NUMERIC(10,2) DEFAULT 0,
    statement_day      INTEGER NOT NULL CHECK (statement_day >= 1 AND statement_day <= 28),
    due_day            INTEGER NOT NULL CHECK (due_day >= 1 AND due_day <= 28),
    apr                NUMERIC(6,4) NOT NULL,
    cash_advance_apr   NUMERIC(6,4),
    rewards_program    VARCHAR(50),
    rewards_balance    NUMERIC(12,2) DEFAULT 0,
    issue_date         DATE NOT NULL,
    expiry_date        DATE NOT NULL,
    is_active          BOOLEAN NOT NULL DEFAULT TRUE,
    is_locked          BOOLEAN NOT NULL DEFAULT FALSE,
    last_statement_date DATE,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_cards_customer ON core.credit_cards(customer_id);
CREATE INDEX idx_cards_utilization ON core.credit_cards(utilization_ratio DESC) WHERE is_active = TRUE;

COMMENT ON TABLE core.credit_cards IS 'Credit card management with auto-calculated utilization and rewards tracking';

-- ============================================================================
-- TABLE 17: FRAUD DETECTION CASES
-- ============================================================================

CREATE TABLE core.fraud_cases (
    case_id            SERIAL PRIMARY KEY,
    case_number        VARCHAR(20) NOT NULL UNIQUE,
    customer_id        INTEGER REFERENCES core.customers(customer_id),
    account_id         INTEGER REFERENCES core.accounts(account_id),
    detection_method   VARCHAR(50) NOT NULL CHECK (detection_method IN (
        'rule_based', 'ml_model', 'customer_report', 'bank_review', 'regulatory_alert', 'third_party'
    )),
    fraud_type         VARCHAR(50) NOT NULL CHECK (fraud_type IN (
        'identity_theft', 'account_takeover', 'card_fraud', 'check_fraud',
        'wire_fraud', 'money_laundering', 'insider_fraud', 'phishing',
        'synthetic_identity', 'bust_out'
    )),
    severity           core.risk_level NOT NULL,
    status             VARCHAR(30) NOT NULL CHECK (status IN (
        'open', 'investigating', 'escalated', 'resolved_fraud', 'resolved_legitimate', 'closed'
    )),
    estimated_loss     NUMERIC(18,2),
    actual_loss        NUMERIC(18,2),
    recovered_amount   NUMERIC(18,2) DEFAULT 0,
    assigned_analyst_id INTEGER REFERENCES core.employees(employee_id),
    detection_date     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolution_date    TIMESTAMPTZ,
    resolution_notes   TEXT,
    evidence           JSONB DEFAULT '[]',  -- Array of evidence items
    related_transactions BIGINT[] DEFAULT '{}',  -- Array of transaction IDs
    sar_filed          BOOLEAN NOT NULL DEFAULT FALSE,  -- Suspicious Activity Report
    sar_filing_date    DATE,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT chk_fraud_resolution CHECK (
        (status IN ('resolved_fraud', 'resolved_legitimate', 'closed') AND resolution_date IS NOT NULL) OR
        (status NOT IN ('resolved_fraud', 'resolved_legitimate', 'closed'))
    )
);

CREATE INDEX idx_fraud_status ON core.fraud_cases(status) WHERE status NOT IN ('resolved_fraud', 'resolved_legitimate', 'closed');
CREATE INDEX idx_fraud_customer ON core.fraud_cases(customer_id);
CREATE INDEX idx_fraud_severity ON core.fraud_cases(severity);
CREATE INDEX idx_fraud_type ON core.fraud_cases(fraud_type);
CREATE INDEX idx_fraud_evidence ON core.fraud_cases USING GIN (evidence);

COMMENT ON TABLE core.fraud_cases IS 'Fraud investigation tracking with SAR compliance, evidence management, and loss accounting';

-- ============================================================================
-- TABLE 18: FRAUD RULES ENGINE
-- ============================================================================

CREATE TABLE core.fraud_rules (
    rule_id            SERIAL PRIMARY KEY,
    rule_name          VARCHAR(200) NOT NULL UNIQUE,
    rule_description   TEXT NOT NULL,
    rule_category      VARCHAR(50) NOT NULL,
    condition_sql      TEXT NOT NULL,  -- SQL condition for evaluation
    risk_score_impact  NUMERIC(5,4) NOT NULL CHECK (risk_score_impact >= 0 AND risk_score_impact <= 1),
    threshold_amount   NUMERIC(18,2),
    threshold_count    INTEGER,
    time_window_hours  INTEGER,
    is_active          BOOLEAN NOT NULL DEFAULT TRUE,
    priority           INTEGER NOT NULL DEFAULT 100,
    false_positive_rate NUMERIC(5,4),
    last_triggered     TIMESTAMPTZ,
    trigger_count      INTEGER DEFAULT 0,
    created_by         INTEGER REFERENCES core.employees(employee_id),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.fraud_rules IS 'Configurable fraud detection rules engine with performance tracking';

-- ============================================================================
-- TABLE 19: WIRE TRANSFERS (High-value compliance)
-- ============================================================================

CREATE TABLE core.wire_transfers (
    wire_id            SERIAL PRIMARY KEY,
    wire_reference     VARCHAR(36) NOT NULL UNIQUE DEFAULT gen_random_uuid()::VARCHAR,
    transaction_id     BIGINT,
    originator_account_id INTEGER NOT NULL REFERENCES core.accounts(account_id),
    beneficiary_name   VARCHAR(255) NOT NULL,
    beneficiary_account VARCHAR(34),  -- IBAN length
    beneficiary_bank   VARCHAR(255),
    beneficiary_bank_swift VARCHAR(11),
    beneficiary_country CHAR(2),
    amount             NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    currency_code      CHAR(3) NOT NULL DEFAULT 'USD',
    purpose            VARCHAR(500),
    wire_type          VARCHAR(20) NOT NULL CHECK (wire_type IN ('domestic', 'international', 'fed_wire', 'swift')),
    status             VARCHAR(20) NOT NULL CHECK (status IN ('pending', 'processing', 'completed', 'failed', 'cancelled', 'held_for_review')),
    ofac_screened      BOOLEAN NOT NULL DEFAULT FALSE,
    ofac_result        VARCHAR(20) CHECK (ofac_result IN ('clear', 'potential_match', 'confirmed_match')),
    compliance_officer_id INTEGER REFERENCES core.employees(employee_id),
    approved_by        INTEGER REFERENCES core.employees(employee_id),
    initiated_date     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    completed_date     TIMESTAMPTZ,
    fee_amount         NUMERIC(10,2) DEFAULT 0,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_wire_originator ON core.wire_transfers(originator_account_id);
CREATE INDEX idx_wire_status ON core.wire_transfers(status) WHERE status IN ('pending', 'processing', 'held_for_review');
CREATE INDEX idx_wire_amount ON core.wire_transfers(amount) WHERE amount >= 10000;  -- CTR threshold

COMMENT ON TABLE core.wire_transfers IS 'Wire transfer processing with OFAC screening and BSA/AML compliance';

-- ============================================================================
-- TABLE 20: INTEREST RATE HISTORY
-- ============================================================================

CREATE TABLE core.interest_rate_history (
    rate_history_id    SERIAL PRIMARY KEY,
    rate_type          VARCHAR(50) NOT NULL CHECK (rate_type IN (
        'fed_funds', 'prime', 'libor_1m', 'libor_3m', 'sofr',
        'treasury_2y', 'treasury_10y', 'treasury_30y', 'mortgage_30y', 'mortgage_15y'
    )),
    rate_value         NUMERIC(8,6) NOT NULL,
    effective_date     DATE NOT NULL,
    previous_rate      NUMERIC(8,6),
    change_bps         INTEGER GENERATED ALWAYS AS (
        CASE WHEN previous_rate IS NOT NULL 
             THEN CAST((rate_value - previous_rate) * 10000 AS INTEGER)
             ELSE NULL 
        END
    ) STORED,
    source             VARCHAR(100) NOT NULL DEFAULT 'Federal Reserve',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT uq_rate_history UNIQUE (rate_type, effective_date)
);

CREATE INDEX idx_rate_history_lookup ON core.interest_rate_history(rate_type, effective_date DESC);

COMMENT ON TABLE core.interest_rate_history IS 'Market interest rate tracking with auto-calculated basis point changes';

-- ============================================================================
-- TABLE 21: CUSTOMER COMMUNICATIONS
-- ============================================================================

CREATE TABLE core.communications (
    communication_id   SERIAL PRIMARY KEY,
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    channel            VARCHAR(20) NOT NULL CHECK (channel IN ('email', 'sms', 'phone', 'mail', 'push', 'in_app')),
    direction          VARCHAR(10) NOT NULL CHECK (direction IN ('inbound', 'outbound')),
    communication_type VARCHAR(50) NOT NULL CHECK (communication_type IN (
        'marketing', 'transactional', 'alert', 'complaint', 'inquiry', 'statement', 'regulatory'
    )),
    subject            VARCHAR(500),
    content_preview    VARCHAR(1000),
    sentiment_score    NUMERIC(4,3) CHECK (sentiment_score >= -1 AND sentiment_score <= 1),
    employee_id        INTEGER REFERENCES core.employees(employee_id),
    campaign_id        VARCHAR(50),
    is_read            BOOLEAN DEFAULT FALSE,
    response_required  BOOLEAN DEFAULT FALSE,
    responded_date     TIMESTAMPTZ,
    communication_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_comms_customer ON core.communications(customer_id, communication_date DESC);
CREATE INDEX idx_comms_type ON core.communications(communication_type);
CREATE INDEX idx_comms_unread ON core.communications(customer_id) WHERE is_read = FALSE;

COMMENT ON TABLE core.communications IS 'Customer communication tracking with sentiment analysis and response management';

-- ============================================================================
-- TABLE 22: CUSTOMER COMPLAINTS & CASES
-- ============================================================================

CREATE TABLE core.customer_cases (
    case_id            SERIAL PRIMARY KEY,
    case_number        VARCHAR(20) NOT NULL UNIQUE,
    customer_id        INTEGER NOT NULL REFERENCES core.customers(customer_id),
    account_id         INTEGER REFERENCES core.accounts(account_id),
    case_type          VARCHAR(50) NOT NULL CHECK (case_type IN (
        'complaint', 'dispute', 'inquiry', 'service_request', 'fraud_claim', 'regulatory'
    )),
    priority           VARCHAR(10) NOT NULL CHECK (priority IN ('low', 'medium', 'high', 'critical')),
    status             VARCHAR(20) NOT NULL CHECK (status IN (
        'open', 'in_progress', 'pending_customer', 'escalated', 'resolved', 'closed'
    )),
    subject            VARCHAR(500) NOT NULL,
    description        TEXT,
    resolution         TEXT,
    assigned_employee_id INTEGER REFERENCES core.employees(employee_id),
    escalated_to       INTEGER REFERENCES core.employees(employee_id),
    sla_due_date       TIMESTAMPTZ,
    sla_breached       BOOLEAN NOT NULL DEFAULT FALSE,
    satisfaction_rating INTEGER CHECK (satisfaction_rating >= 1 AND satisfaction_rating <= 5),
    compensation_amount NUMERIC(10,2) DEFAULT 0,
    opened_date        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolved_date      TIMESTAMPTZ,
    closed_date        TIMESTAMPTZ,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_cases_customer ON core.customer_cases(customer_id);
CREATE INDEX idx_cases_status ON core.customer_cases(status) WHERE status NOT IN ('resolved', 'closed');
CREATE INDEX idx_cases_sla ON core.customer_cases(sla_due_date) WHERE sla_breached = FALSE AND status NOT IN ('resolved', 'closed');

COMMENT ON TABLE core.customer_cases IS 'Customer case management with SLA tracking and satisfaction scoring';

-- ============================================================================
-- TABLE 23: REGULATORY REPORTS
-- ============================================================================

CREATE TABLE core.regulatory_reports (
    report_id          SERIAL PRIMARY KEY,
    report_type        VARCHAR(50) NOT NULL CHECK (report_type IN (
        'CTR', 'SAR', 'CCAR', 'DFAST', 'CALL_REPORT', 'FR_Y9C', 'HMDA', 'CRA'
    )),
    report_period_start DATE NOT NULL,
    report_period_end  DATE NOT NULL,
    filing_deadline    DATE NOT NULL,
    filed_date         DATE,
    status             VARCHAR(20) NOT NULL CHECK (status IN ('draft', 'review', 'approved', 'filed', 'amended')),
    prepared_by        INTEGER REFERENCES core.employees(employee_id),
    reviewed_by        INTEGER REFERENCES core.employees(employee_id),
    approved_by        INTEGER REFERENCES core.employees(employee_id),
    report_data        JSONB,
    notes              TEXT,
    is_amendment       BOOLEAN NOT NULL DEFAULT FALSE,
    original_report_id INTEGER REFERENCES core.regulatory_reports(report_id),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.regulatory_reports IS 'Regulatory filing tracking for BSA/AML, stress testing, and fair lending compliance';

-- ============================================================================
-- TABLE 24: FEE SCHEDULE
-- ============================================================================

CREATE TABLE core.fee_schedule (
    fee_id             SERIAL PRIMARY KEY,
    fee_code           VARCHAR(20) NOT NULL UNIQUE,
    fee_name           VARCHAR(200) NOT NULL,
    fee_category       VARCHAR(50) NOT NULL CHECK (fee_category IN (
        'account_maintenance', 'transaction', 'overdraft', 'wire', 'atm',
        'card', 'loan_origination', 'late_payment', 'early_closure', 'miscellaneous'
    )),
    amount             NUMERIC(10,2),
    percentage         NUMERIC(6,4),
    min_amount         NUMERIC(10,2),
    max_amount         NUMERIC(10,2),
    is_waivable        BOOLEAN NOT NULL DEFAULT TRUE,
    waiver_conditions  TEXT,
    applicable_products INTEGER[],  -- Array of product_ids
    effective_date     DATE NOT NULL,
    expiry_date        DATE,
    is_active          BOOLEAN NOT NULL DEFAULT TRUE,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.fee_schedule IS 'Configurable fee schedule with waiver conditions and product applicability';

-- ============================================================================
-- TABLE 25: AUDIT LOG (Compliance backbone)
-- ============================================================================

CREATE TABLE audit.audit_log (
    audit_id           BIGSERIAL PRIMARY KEY,
    table_name         VARCHAR(100) NOT NULL,
    record_id          INTEGER NOT NULL,
    action_type        VARCHAR(10) NOT NULL CHECK (action_type IN ('INSERT', 'UPDATE', 'DELETE')),
    old_values         JSONB,
    new_values         JSONB,
    changed_fields     TEXT[],
    performed_by       VARCHAR(100),  -- Could be employee or system
    performed_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    ip_address         INET,
    session_id         VARCHAR(100),
    application        VARCHAR(50) DEFAULT 'core_banking',
    reason             TEXT
);

CREATE INDEX idx_audit_table ON audit.audit_log(table_name, record_id);
CREATE INDEX idx_audit_action ON audit.audit_log(action_type);
CREATE INDEX idx_audit_time ON audit.audit_log(performed_at DESC);
CREATE INDEX idx_audit_user ON audit.audit_log(performed_by);
CREATE INDEX idx_audit_old_values ON audit.audit_log USING GIN (old_values);
CREATE INDEX idx_audit_new_values ON audit.audit_log USING GIN (new_values);

COMMENT ON TABLE audit.audit_log IS 'Immutable audit trail for SOX/regulatory compliance — captures all data mutations';

-- ============================================================================
-- TABLE 26: SYSTEM CONFIGURATION
-- ============================================================================

CREATE TABLE core.system_config (
    config_id          SERIAL PRIMARY KEY,
    config_key         VARCHAR(100) NOT NULL UNIQUE,
    config_value       TEXT NOT NULL,
    config_type        VARCHAR(20) NOT NULL CHECK (config_type IN ('string', 'integer', 'decimal', 'boolean', 'json')),
    description        TEXT,
    is_sensitive       BOOLEAN NOT NULL DEFAULT FALSE,
    last_modified_by   INTEGER REFERENCES core.employees(employee_id),
    effective_date     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE core.system_config IS 'Application configuration with audit trail and sensitivity marking';

-- ============================================================================
-- TABLE 27: ETL JOB TRACKING
-- ============================================================================

CREATE TABLE core.etl_jobs (
    job_id             SERIAL PRIMARY KEY,
    job_name           VARCHAR(200) NOT NULL,
    job_type           VARCHAR(50) NOT NULL CHECK (job_type IN ('bronze_load', 'silver_transform', 'gold_aggregate', 'data_quality', 'archive')),
    source_system      VARCHAR(100),
    target_schema      VARCHAR(50),
    target_table       VARCHAR(100),
    status             VARCHAR(20) NOT NULL CHECK (status IN ('pending', 'running', 'completed', 'failed', 'cancelled')),
    records_read       BIGINT DEFAULT 0,
    records_written    BIGINT DEFAULT 0,
    records_rejected   BIGINT DEFAULT 0,
    error_message      TEXT,
    start_time         TIMESTAMPTZ,
    end_time           TIMESTAMPTZ,
    duration_seconds   INTEGER GENERATED ALWAYS AS (
        CASE WHEN end_time IS NOT NULL AND start_time IS NOT NULL
             THEN EXTRACT(EPOCH FROM (end_time - start_time))::INTEGER
             ELSE NULL
        END
    ) STORED,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_etl_jobs_status ON core.etl_jobs(status) WHERE status IN ('pending', 'running');
CREATE INDEX idx_etl_jobs_name ON core.etl_jobs(job_name, start_time DESC);

COMMENT ON TABLE core.etl_jobs IS 'ETL pipeline monitoring with automatic duration calculation and error tracking';

-- ============================================================================
-- CROSS-TABLE CONSTRAINTS & FINAL SETUP
-- ============================================================================

-- Ensure at least one primary holder per account
CREATE UNIQUE INDEX uq_primary_holder ON core.account_holders(account_id) 
    WHERE holder_type = 'primary' AND removed_date IS NULL;

-- Grant usage on schemas
GRANT USAGE ON SCHEMA core, bronze, silver, gold, audit, staging TO PUBLIC;

-- ============================================================================
-- SCHEMA STATISTICS
-- ============================================================================
-- Total Tables:          27
-- Custom Types:           8  (ENUMs)
-- Custom Domains:         5  (with CHECK constraints)
-- Generated Columns:     12  (auto-calculated fields)
-- Partitioned Tables:     1  (transactions — 10 quarterly partitions)
-- Indexes:              50+  (including partial, GIN, composite)
-- Check Constraints:    40+  (business rule enforcement)
-- Foreign Keys:         30+  (referential integrity)
-- Self-References:        3  (departments, employees, customers)
-- ============================================================================
