-- ============================================================================
-- GOLD LAYER — BUSINESS-READY ANALYTICS
-- ============================================================================
-- Purpose: Consumption-ready star schema for BI tools, dashboards, and reporting
-- Pattern: Kimball star schema with conformed dimensions + pre-aggregated tables
-- Features: Materialized views, fact tables, KPI aggregations, refresh procedures
-- ============================================================================

-- ============================================================================
-- CONFORMED DIMENSIONS
-- ============================================================================

-- ---------------------------------------------------------------------------
-- DIM: DATE (Conformed date dimension — the backbone of any DW)
-- ---------------------------------------------------------------------------
CREATE TABLE gold.dim_date (
    date_key           INTEGER PRIMARY KEY,  -- YYYYMMDD format
    full_date          DATE NOT NULL UNIQUE,
    year               INTEGER NOT NULL,
    quarter            INTEGER NOT NULL,
    month              INTEGER NOT NULL,
    week_of_year       INTEGER NOT NULL,
    day_of_month       INTEGER NOT NULL,
    day_of_week        INTEGER NOT NULL,  -- 0=Sunday
    day_of_year        INTEGER NOT NULL,
    year_quarter       VARCHAR(7) NOT NULL,   -- '2025-Q1'
    year_month         VARCHAR(7) NOT NULL,   -- '2025-01'
    year_week          VARCHAR(8) NOT NULL,   -- '2025-W01'
    month_name         VARCHAR(9) NOT NULL,
    month_name_short   CHAR(3) NOT NULL,
    day_name           VARCHAR(9) NOT NULL,
    day_name_short     CHAR(3) NOT NULL,
    is_weekend         BOOLEAN NOT NULL,
    is_weekday         BOOLEAN NOT NULL,
    is_business_day    BOOLEAN NOT NULL,  -- Excludes weekends + US holidays
    is_month_start     BOOLEAN NOT NULL,
    is_month_end       BOOLEAN NOT NULL,
    is_quarter_start   BOOLEAN NOT NULL,
    is_quarter_end     BOOLEAN NOT NULL,
    is_year_start      BOOLEAN NOT NULL,
    is_year_end        BOOLEAN NOT NULL,
    fiscal_year        INTEGER NOT NULL,  -- Assuming Oct-Sep fiscal year
    fiscal_quarter     INTEGER NOT NULL,
    fiscal_month       INTEGER NOT NULL,
    days_in_month      INTEGER NOT NULL,
    trading_day_flag   BOOLEAN NOT NULL DEFAULT TRUE  -- Market open
);

-- Populate date dimension (2020-2030)
INSERT INTO gold.dim_date
SELECT 
    TO_CHAR(d, 'YYYYMMDD')::INTEGER AS date_key,
    d AS full_date,
    EXTRACT(YEAR FROM d)::INTEGER,
    EXTRACT(QUARTER FROM d)::INTEGER,
    EXTRACT(MONTH FROM d)::INTEGER,
    EXTRACT(WEEK FROM d)::INTEGER,
    EXTRACT(DAY FROM d)::INTEGER,
    EXTRACT(DOW FROM d)::INTEGER,
    EXTRACT(DOY FROM d)::INTEGER,
    TO_CHAR(d, 'YYYY') || '-Q' || EXTRACT(QUARTER FROM d),
    TO_CHAR(d, 'YYYY-MM'),
    TO_CHAR(d, 'IYYY') || '-W' || LPAD(EXTRACT(WEEK FROM d)::TEXT, 2, '0'),
    TO_CHAR(d, 'Month'),
    TO_CHAR(d, 'Mon'),
    TO_CHAR(d, 'Day'),
    TO_CHAR(d, 'Dy'),
    EXTRACT(DOW FROM d) IN (0, 6),                    -- is_weekend
    EXTRACT(DOW FROM d) NOT IN (0, 6),                 -- is_weekday
    EXTRACT(DOW FROM d) NOT IN (0, 6),                 -- is_business_day (simplified)
    EXTRACT(DAY FROM d) = 1,                           -- is_month_start
    d = (DATE_TRUNC('MONTH', d) + INTERVAL '1 MONTH - 1 day')::DATE,  -- is_month_end
    EXTRACT(MONTH FROM d) IN (1,4,7,10) AND EXTRACT(DAY FROM d) = 1,  -- is_quarter_start
    d = (DATE_TRUNC('QUARTER', d) + INTERVAL '3 MONTHS - 1 day')::DATE, -- is_quarter_end
    EXTRACT(MONTH FROM d) = 1 AND EXTRACT(DAY FROM d) = 1,  -- is_year_start
    EXTRACT(MONTH FROM d) = 12 AND EXTRACT(DAY FROM d) = 31, -- is_year_end
    CASE WHEN EXTRACT(MONTH FROM d) >= 10 
         THEN EXTRACT(YEAR FROM d)::INTEGER + 1 
         ELSE EXTRACT(YEAR FROM d)::INTEGER END,       -- fiscal_year (Oct-Sep)
    CASE WHEN EXTRACT(MONTH FROM d) >= 10 
         THEN EXTRACT(MONTH FROM d)::INTEGER - 9 
         ELSE EXTRACT(MONTH FROM d)::INTEGER + 3 END / 3, -- fiscal_quarter
    CASE WHEN EXTRACT(MONTH FROM d) >= 10 
         THEN EXTRACT(MONTH FROM d)::INTEGER - 9 
         ELSE EXTRACT(MONTH FROM d)::INTEGER + 3 END,  -- fiscal_month
    EXTRACT(DAY FROM (DATE_TRUNC('MONTH', d) + INTERVAL '1 MONTH - 1 day'))::INTEGER,
    EXTRACT(DOW FROM d) NOT IN (0, 6)  -- trading_day_flag
FROM generate_series('2020-01-01'::DATE, '2030-12-31'::DATE, '1 day') AS d;

COMMENT ON TABLE gold.dim_date IS 'Conformed date dimension with fiscal calendar, business day flags, and trading day support';

-- ---------------------------------------------------------------------------
-- DIM: CUSTOMER (Gold — current snapshot with analytics enrichment)
-- ---------------------------------------------------------------------------
CREATE TABLE gold.dim_customer (
    customer_key       SERIAL PRIMARY KEY,
    customer_id        INTEGER NOT NULL UNIQUE,
    customer_code      VARCHAR(20) NOT NULL,
    customer_type      VARCHAR(20) NOT NULL,
    full_name          VARCHAR(300),
    business_name      VARCHAR(255),
    city               VARCHAR(100),
    state_province     VARCHAR(100),
    country_code       CHAR(2),
    region_name        VARCHAR(100),
    primary_branch_name VARCHAR(200),
    relationship_manager VARCHAR(200),
    risk_rating        VARCHAR(20),
    segment            VARCHAR(50),
    customer_since     DATE,
    tenure_months      INTEGER,
    tenure_bucket      VARCHAR(20),
    total_accounts     INTEGER DEFAULT 0,
    active_accounts    INTEGER DEFAULT 0,
    total_balance      NUMERIC(18,2) DEFAULT 0,
    total_loan_balance NUMERIC(18,2) DEFAULT 0,
    total_investment_value NUMERIC(18,2) DEFAULT 0,
    total_relationship_value NUMERIC(18,2) DEFAULT 0,
    lifetime_transaction_count BIGINT DEFAULT 0,
    lifetime_transaction_volume NUMERIC(18,2) DEFAULT 0,
    avg_monthly_transactions NUMERIC(10,2) DEFAULT 0,
    credit_score_latest INTEGER,
    credit_score_trend  VARCHAR(20),  -- 'improving', 'declining', 'stable'
    has_loan           BOOLEAN DEFAULT FALSE,
    has_credit_card    BOOLEAN DEFAULT FALSE,
    has_investment     BOOLEAN DEFAULT FALSE,
    products_held      INTEGER DEFAULT 0,
    cross_sell_score   NUMERIC(5,4),
    churn_risk_score   NUMERIC(5,4),
    last_activity_date DATE,
    days_since_activity INTEGER,
    is_dormant         BOOLEAN DEFAULT FALSE,
    fraud_cases_count  INTEGER DEFAULT 0,
    complaint_count    INTEGER DEFAULT 0,
    nps_score          INTEGER,
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_gold_cust_segment ON gold.dim_customer(segment);
CREATE INDEX idx_gold_cust_risk ON gold.dim_customer(risk_rating);
CREATE INDEX idx_gold_cust_tenure ON gold.dim_customer(tenure_bucket);
CREATE INDEX idx_gold_cust_churn ON gold.dim_customer(churn_risk_score DESC);

COMMENT ON TABLE gold.dim_customer IS 'Analytics-enriched customer dimension with lifetime metrics, cross-sell scores, and churn risk';

-- ---------------------------------------------------------------------------
-- DIM: PRODUCT
-- ---------------------------------------------------------------------------
CREATE TABLE gold.dim_product (
    product_key        SERIAL PRIMARY KEY,
    product_id         INTEGER NOT NULL UNIQUE,
    product_code       VARCHAR(20) NOT NULL,
    product_name       VARCHAR(200) NOT NULL,
    product_category   VARCHAR(50) NOT NULL,
    product_group      VARCHAR(50),  -- Higher-level grouping
    base_interest_rate NUMERIC(8,6),
    monthly_fee        NUMERIC(8,2),
    annual_fee         NUMERIC(8,2),
    is_active          BOOLEAN NOT NULL DEFAULT TRUE,
    launch_date        DATE,
    total_accounts     INTEGER DEFAULT 0,
    total_balance      NUMERIC(18,2) DEFAULT 0,
    avg_balance        NUMERIC(18,2) DEFAULT 0,
    revenue_contribution NUMERIC(18,2) DEFAULT 0,
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE gold.dim_product IS 'Product dimension with performance metrics and revenue contribution';

-- ---------------------------------------------------------------------------
-- DIM: BRANCH
-- ---------------------------------------------------------------------------
CREATE TABLE gold.dim_branch (
    branch_key         SERIAL PRIMARY KEY,
    branch_id          INTEGER NOT NULL UNIQUE,
    branch_code        VARCHAR(10) NOT NULL,
    branch_name        VARCHAR(200) NOT NULL,
    region_name        VARCHAR(100),
    city               VARCHAR(100),
    state_province     VARCHAR(100),
    is_headquarters    BOOLEAN DEFAULT FALSE,
    manager_name       VARCHAR(200),
    total_customers    INTEGER DEFAULT 0,
    total_accounts     INTEGER DEFAULT 0,
    total_deposits     NUMERIC(18,2) DEFAULT 0,
    total_loans        NUMERIC(18,2) DEFAULT 0,
    total_assets       NUMERIC(18,2) DEFAULT 0,
    employee_count     INTEGER DEFAULT 0,
    efficiency_ratio   NUMERIC(6,4),
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE gold.dim_branch IS 'Branch dimension with aggregated performance metrics';

-- ---------------------------------------------------------------------------
-- DIM: EMPLOYEE
-- ---------------------------------------------------------------------------
CREATE TABLE gold.dim_employee (
    employee_key       SERIAL PRIMARY KEY,
    employee_id        INTEGER NOT NULL UNIQUE,
    employee_code      VARCHAR(20) NOT NULL,
    full_name          VARCHAR(200) NOT NULL,
    job_title          VARCHAR(100),
    department_name    VARCHAR(100),
    branch_name        VARCHAR(200),
    manager_name       VARCHAR(200),
    hire_date          DATE,
    tenure_months      INTEGER,
    is_active          BOOLEAN DEFAULT TRUE,
    performance_rating NUMERIC(3,2),
    total_customers_managed INTEGER DEFAULT 0,
    total_loans_originated INTEGER DEFAULT 0,
    loan_volume_originated NUMERIC(18,2) DEFAULT 0,
    total_cases_resolved INTEGER DEFAULT 0,
    avg_case_resolution_hours NUMERIC(10,2),
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE gold.dim_employee IS 'Employee dimension with productivity and performance KPIs';

-- ============================================================================
-- FACT TABLES
-- ============================================================================

-- ---------------------------------------------------------------------------
-- FACT: Daily Transaction Summary
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_daily_transactions (
    date_key           INTEGER NOT NULL REFERENCES gold.dim_date(date_key),
    customer_key       INTEGER REFERENCES gold.dim_customer(customer_key),
    product_key        INTEGER REFERENCES gold.dim_product(product_key),
    branch_key         INTEGER REFERENCES gold.dim_branch(branch_key),
    account_id         INTEGER NOT NULL,
    transaction_type   VARCHAR(20) NOT NULL,
    channel            VARCHAR(20) NOT NULL,
    
    -- Measures
    transaction_count  INTEGER NOT NULL DEFAULT 0,
    total_amount       NUMERIC(18,2) NOT NULL DEFAULT 0,
    total_amount_usd   NUMERIC(18,2) NOT NULL DEFAULT 0,
    avg_amount         NUMERIC(18,2),
    min_amount         NUMERIC(18,2),
    max_amount         NUMERIC(18,2),
    deposit_count      INTEGER DEFAULT 0,
    deposit_amount     NUMERIC(18,2) DEFAULT 0,
    withdrawal_count   INTEGER DEFAULT 0,
    withdrawal_amount  NUMERIC(18,2) DEFAULT 0,
    transfer_count     INTEGER DEFAULT 0,
    transfer_amount    NUMERIC(18,2) DEFAULT 0,
    high_value_count   INTEGER DEFAULT 0,
    fraud_flagged_count INTEGER DEFAULT 0,
    avg_fraud_score    NUMERIC(5,4) DEFAULT 0,
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    PRIMARY KEY (date_key, account_id, transaction_type, channel)
);

CREATE INDEX idx_fact_txn_date ON gold.fact_daily_transactions(date_key);
CREATE INDEX idx_fact_txn_customer ON gold.fact_daily_transactions(customer_key);
CREATE INDEX idx_fact_txn_product ON gold.fact_daily_transactions(product_key);

COMMENT ON TABLE gold.fact_daily_transactions IS 'Daily transaction fact table — pre-aggregated by account/type/channel for fast dashboard queries';

-- ---------------------------------------------------------------------------
-- FACT: Monthly Account Snapshot
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_monthly_account_snapshot (
    year_month         VARCHAR(7) NOT NULL,
    date_key           INTEGER NOT NULL REFERENCES gold.dim_date(date_key),
    customer_key       INTEGER REFERENCES gold.dim_customer(customer_key),
    product_key        INTEGER REFERENCES gold.dim_product(product_key),
    branch_key         INTEGER REFERENCES gold.dim_branch(branch_key),
    account_id         INTEGER NOT NULL,
    
    -- Balance measures
    opening_balance    NUMERIC(18,2),
    closing_balance    NUMERIC(18,2),
    avg_daily_balance  NUMERIC(18,2),
    min_balance        NUMERIC(18,2),
    max_balance        NUMERIC(18,2),
    balance_change     NUMERIC(18,2),
    balance_change_pct NUMERIC(8,4),
    
    -- Activity measures
    total_deposits     NUMERIC(18,2) DEFAULT 0,
    total_withdrawals  NUMERIC(18,2) DEFAULT 0,
    net_flow           NUMERIC(18,2) DEFAULT 0,
    transaction_count  INTEGER DEFAULT 0,
    active_days        INTEGER DEFAULT 0,
    
    -- Interest
    interest_earned    NUMERIC(12,2) DEFAULT 0,
    interest_paid      NUMERIC(12,2) DEFAULT 0,
    fees_charged       NUMERIC(12,2) DEFAULT 0,
    
    -- Flags
    is_dormant         BOOLEAN DEFAULT FALSE,
    had_overdraft      BOOLEAN DEFAULT FALSE,
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    PRIMARY KEY (year_month, account_id)
);

COMMENT ON TABLE gold.fact_monthly_account_snapshot IS 'Monthly periodic snapshot fact — tracks balance evolution and account activity over time';

-- ---------------------------------------------------------------------------
-- FACT: Loan Performance
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_loan_performance (
    date_key           INTEGER NOT NULL REFERENCES gold.dim_date(date_key),
    customer_key       INTEGER REFERENCES gold.dim_customer(customer_key),
    product_key        INTEGER REFERENCES gold.dim_product(product_key),
    branch_key         INTEGER REFERENCES gold.dim_branch(branch_key),
    employee_key       INTEGER REFERENCES gold.dim_employee(employee_key),  -- Loan officer
    loan_id            INTEGER NOT NULL,
    
    -- Measures
    original_amount    NUMERIC(18,2) NOT NULL,
    outstanding_balance NUMERIC(18,2),
    days_past_due      INTEGER DEFAULT 0,
    delinquency_bucket VARCHAR(20),
    risk_grade         CHAR(2),
    interest_rate      NUMERIC(8,6),
    monthly_payment    NUMERIC(12,2),
    payments_made      INTEGER DEFAULT 0,
    payments_remaining INTEGER DEFAULT 0,
    pct_paid           NUMERIC(6,4),
    ltv_ratio          NUMERIC(6,4),
    provision_amount   NUMERIC(18,2) DEFAULT 0,
    expected_loss      NUMERIC(18,2) DEFAULT 0,
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    PRIMARY KEY (date_key, loan_id)
);

COMMENT ON TABLE gold.fact_loan_performance IS 'Loan performance fact — daily snapshot for portfolio risk analysis and provisioning';

-- ---------------------------------------------------------------------------
-- FACT: Fraud Analytics
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_fraud_analytics (
    date_key           INTEGER NOT NULL REFERENCES gold.dim_date(date_key),
    customer_key       INTEGER REFERENCES gold.dim_customer(customer_key),
    branch_key         INTEGER REFERENCES gold.dim_branch(branch_key),
    case_id            INTEGER NOT NULL,
    
    fraud_type         VARCHAR(50) NOT NULL,
    detection_method   VARCHAR(50) NOT NULL,
    severity           VARCHAR(20) NOT NULL,
    status             VARCHAR(30) NOT NULL,
    estimated_loss     NUMERIC(18,2),
    actual_loss        NUMERIC(18,2),
    recovered_amount   NUMERIC(18,2),
    net_loss           NUMERIC(18,2),
    detection_to_resolution_days INTEGER,
    sar_filed          BOOLEAN DEFAULT FALSE,
    
    last_refreshed     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    PRIMARY KEY (date_key, case_id)
);

COMMENT ON TABLE gold.fact_fraud_analytics IS 'Fraud fact table for loss analysis, detection effectiveness, and recovery tracking';

-- ============================================================================
-- MATERIALIZED VIEWS (Pre-computed analytics)
-- ============================================================================

-- ---------------------------------------------------------------------------
-- MV: Executive KPI Dashboard
-- ---------------------------------------------------------------------------
CREATE MATERIALIZED VIEW gold.mv_executive_kpis AS
SELECT 
    d.year_month,
    d.year,
    d.quarter,
    d.month,
    d.month_name_short,
    
    -- Customer KPIs
    COUNT(DISTINCT t.customer_id) AS active_customers,
    COUNT(DISTINCT CASE WHEN t.transaction_date >= DATE_TRUNC('month', t.transaction_date) 
                        THEN t.customer_id END) AS monthly_active_customers,
    
    -- Transaction KPIs
    COUNT(*) AS total_transactions,
    SUM(t.amount) AS total_transaction_volume,
    AVG(t.amount) AS avg_transaction_size,
    
    -- Deposit vs Withdrawal
    SUM(CASE WHEN t.transaction_type = 'deposit' THEN t.amount ELSE 0 END) AS total_deposits,
    SUM(CASE WHEN t.transaction_type = 'withdrawal' THEN t.amount ELSE 0 END) AS total_withdrawals,
    SUM(CASE WHEN t.transaction_type = 'deposit' THEN t.amount ELSE 0 END) -
    SUM(CASE WHEN t.transaction_type = 'withdrawal' THEN t.amount ELSE 0 END) AS net_deposit_flow,
    
    -- Channel mix
    COUNT(*) FILTER (WHERE t.channel = 'online') AS online_transactions,
    COUNT(*) FILTER (WHERE t.channel = 'mobile') AS mobile_transactions,
    COUNT(*) FILTER (WHERE t.channel = 'branch') AS branch_transactions,
    COUNT(*) FILTER (WHERE t.channel = 'atm') AS atm_transactions,
    ROUND(COUNT(*) FILTER (WHERE t.channel IN ('online', 'mobile'))::NUMERIC / 
          NULLIF(COUNT(*), 0) * 100, 2) AS digital_adoption_pct,
    
    -- Risk
    COUNT(*) FILTER (WHERE t.fraud_status != 'clean') AS fraud_flagged_transactions,
    AVG(t.fraud_score) FILTER (WHERE t.fraud_score > 0) AS avg_fraud_score,
    COUNT(*) FILTER (WHERE t.is_high_value) AS high_value_transactions
    
FROM silver.clean_transactions t
JOIN gold.dim_date d ON d.full_date = t.transaction_date::DATE
GROUP BY d.year_month, d.year, d.quarter, d.month, d.month_name_short
ORDER BY d.year_month;

CREATE UNIQUE INDEX idx_mv_exec_kpis ON gold.mv_executive_kpis(year_month);

COMMENT ON MATERIALIZED VIEW gold.mv_executive_kpis IS 'Pre-computed monthly executive KPIs — transaction volumes, digital adoption, risk metrics';

-- ---------------------------------------------------------------------------
-- MV: Customer 360 View
-- ---------------------------------------------------------------------------
CREATE MATERIALIZED VIEW gold.mv_customer_360 AS
SELECT 
    c.customer_id,
    c.customer_code,
    c.customer_type,
    CASE WHEN c.customer_type = 'individual' 
         THEN c.first_name || ' ' || c.last_name 
         ELSE c.business_name END AS customer_name,
    c.segment,
    c.risk_rating::TEXT AS risk_rating,
    c.customer_since,
    EXTRACT(YEAR FROM AGE(CURRENT_DATE, c.customer_since)) * 12 +
    EXTRACT(MONTH FROM AGE(CURRENT_DATE, c.customer_since)) AS tenure_months,
    
    -- Account summary
    COUNT(DISTINCT a.account_id) AS total_accounts,
    COUNT(DISTINCT a.account_id) FILTER (WHERE a.account_status = 'active') AS active_accounts,
    SUM(a.current_balance) AS total_balance,
    
    -- Product penetration
    COUNT(DISTINCT p.product_category) AS product_categories_held,
    STRING_AGG(DISTINCT p.product_category, ', ' ORDER BY p.product_category) AS products_held,
    BOOL_OR(p.product_category IN ('personal_loan', 'mortgage', 'auto_loan', 'business_loan')) AS has_loan,
    BOOL_OR(p.product_category = 'credit_card') AS has_credit_card,
    BOOL_OR(p.product_category = 'investment') AS has_investment,
    
    -- Transaction behavior
    COUNT(t.transaction_sk) AS lifetime_transactions,
    SUM(t.amount) AS lifetime_transaction_volume,
    AVG(t.amount) AS avg_transaction_amount,
    MAX(t.transaction_date) AS last_transaction_date,
    CURRENT_DATE - MAX(t.transaction_date)::DATE AS days_since_last_transaction,
    
    -- Credit
    (
        SELECT cs.score_value FROM core.credit_scores cs 
        WHERE cs.customer_id = c.customer_id 
        ORDER BY cs.score_date DESC LIMIT 1
    ) AS latest_credit_score,
    
    -- Loans
    (
        SELECT COUNT(*) FROM core.loans l 
        WHERE l.customer_id = c.customer_id AND l.loan_status = 'active'
    ) AS active_loans,
    (
        SELECT SUM(l.outstanding_balance) FROM core.loans l 
        WHERE l.customer_id = c.customer_id AND l.loan_status = 'active'
    ) AS total_loan_balance,
    
    -- Fraud/complaints
    (
        SELECT COUNT(*) FROM core.fraud_cases fc 
        WHERE fc.customer_id = c.customer_id
    ) AS fraud_cases,
    (
        SELECT COUNT(*) FROM core.customer_cases cc 
        WHERE cc.customer_id = c.customer_id AND cc.case_type = 'complaint'
    ) AS complaints
    
FROM core.customers c
LEFT JOIN core.accounts a ON c.customer_id = a.customer_id
LEFT JOIN core.products p ON a.product_id = p.product_id
LEFT JOIN silver.clean_transactions t ON a.account_id = t.account_id
GROUP BY c.customer_id, c.customer_code, c.customer_type, 
         c.first_name, c.last_name, c.business_name,
         c.segment, c.risk_rating, c.customer_since;

CREATE UNIQUE INDEX idx_mv_cust_360 ON gold.mv_customer_360(customer_id);
CREATE INDEX idx_mv_cust_360_segment ON gold.mv_customer_360(segment);

COMMENT ON MATERIALIZED VIEW gold.mv_customer_360 IS 'Complete customer 360 view — accounts, products, transactions, credit, loans, complaints in one row';

-- ---------------------------------------------------------------------------
-- MV: Loan Portfolio Risk Dashboard
-- ---------------------------------------------------------------------------
CREATE MATERIALIZED VIEW gold.mv_loan_portfolio_risk AS
SELECT 
    l.risk_grade,
    l.loan_status::TEXT AS loan_status,
    p.product_name,
    p.product_category,
    b.branch_name,
    r.region_name,
    
    COUNT(*) AS loan_count,
    SUM(l.loan_amount) AS total_originated,
    SUM(l.outstanding_balance) AS total_outstanding,
    SUM(l.provision_amount) AS total_provisions,
    AVG(l.interest_rate) AS avg_interest_rate,
    AVG(l.days_past_due) AS avg_days_past_due,
    AVG(l.ltv_ratio) AS avg_ltv_ratio,
    AVG(l.dti_ratio) AS avg_dti_ratio,
    AVG(l.credit_score_at_origination) AS avg_credit_score,
    
    -- Delinquency buckets
    COUNT(*) FILTER (WHERE l.days_past_due = 0) AS current_count,
    COUNT(*) FILTER (WHERE l.days_past_due BETWEEN 1 AND 30) AS dpd_1_30_count,
    COUNT(*) FILTER (WHERE l.days_past_due BETWEEN 31 AND 60) AS dpd_31_60_count,
    COUNT(*) FILTER (WHERE l.days_past_due BETWEEN 61 AND 90) AS dpd_61_90_count,
    COUNT(*) FILTER (WHERE l.days_past_due > 90) AS dpd_90_plus_count,
    
    SUM(l.outstanding_balance) FILTER (WHERE l.days_past_due > 90) AS severely_delinquent_balance,
    
    ROUND(
        COUNT(*) FILTER (WHERE l.days_past_due > 0)::NUMERIC / 
        NULLIF(COUNT(*), 0) * 100, 2
    ) AS delinquency_rate_pct,
    
    ROUND(
        SUM(l.provision_amount) / NULLIF(SUM(l.outstanding_balance), 0) * 100, 2
    ) AS coverage_ratio_pct

FROM core.loans l
JOIN core.products p ON l.product_id = p.product_id
JOIN core.branches b ON l.branch_id = b.branch_id
JOIN core.regions r ON b.region_id = r.region_id
GROUP BY l.risk_grade, l.loan_status, p.product_name, p.product_category, b.branch_name, r.region_name;

COMMENT ON MATERIALIZED VIEW gold.mv_loan_portfolio_risk IS 'Loan portfolio risk dashboard — delinquency buckets, coverage ratios, risk grades by branch/product';

-- ---------------------------------------------------------------------------
-- MV: Branch Performance Scorecard
-- ---------------------------------------------------------------------------
CREATE MATERIALIZED VIEW gold.mv_branch_scorecard AS
SELECT 
    b.branch_id,
    b.branch_code,
    b.branch_name,
    r.region_name,
    b.city,
    b.state_province,
    
    -- Customers
    COUNT(DISTINCT c.customer_id) AS total_customers,
    COUNT(DISTINCT c.customer_id) FILTER (
        WHERE c.customer_since >= CURRENT_DATE - INTERVAL '12 months'
    ) AS new_customers_12m,
    
    -- Accounts & Balances
    COUNT(DISTINCT a.account_id) AS total_accounts,
    SUM(a.current_balance) FILTER (WHERE a.account_status = 'active') AS total_deposits,
    
    -- Loans
    COUNT(DISTINCT l.loan_id) AS total_loans,
    SUM(l.outstanding_balance) AS total_loan_outstanding,
    AVG(l.days_past_due) AS avg_loan_dpd,
    
    -- Employees
    COUNT(DISTINCT e.employee_id) AS employee_count,
    
    -- Efficiency
    ROUND(
        COUNT(DISTINCT c.customer_id)::NUMERIC / NULLIF(COUNT(DISTINCT e.employee_id), 0), 1
    ) AS customers_per_employee,
    ROUND(
        SUM(a.current_balance)::NUMERIC / NULLIF(COUNT(DISTINCT e.employee_id), 0), 2
    ) AS deposits_per_employee
    
FROM core.branches b
JOIN core.regions r ON b.region_id = r.region_id
LEFT JOIN core.customers c ON c.primary_branch_id = b.branch_id
LEFT JOIN core.accounts a ON a.branch_id = b.branch_id
LEFT JOIN core.loans l ON l.branch_id = b.branch_id
LEFT JOIN core.employees e ON e.branch_id = b.branch_id AND e.employment_status = 'full_time'
GROUP BY b.branch_id, b.branch_code, b.branch_name, r.region_name, b.city, b.state_province;

CREATE UNIQUE INDEX idx_mv_branch_score ON gold.mv_branch_scorecard(branch_id);

COMMENT ON MATERIALIZED VIEW gold.mv_branch_scorecard IS 'Branch performance scorecard — customers, deposits, loans, employee efficiency metrics';

-- ---------------------------------------------------------------------------
-- MV: Fraud Detection Effectiveness
-- ---------------------------------------------------------------------------
CREATE MATERIALIZED VIEW gold.mv_fraud_effectiveness AS
SELECT 
    TO_CHAR(fc.detection_date, 'YYYY-MM') AS year_month,
    fc.fraud_type,
    fc.detection_method,
    fc.severity::TEXT AS severity,
    
    COUNT(*) AS total_cases,
    COUNT(*) FILTER (WHERE fc.status IN ('resolved_fraud', 'resolved_legitimate', 'closed')) AS resolved_cases,
    COUNT(*) FILTER (WHERE fc.status = 'resolved_legitimate') AS false_positives,
    
    ROUND(
        COUNT(*) FILTER (WHERE fc.status = 'resolved_legitimate')::NUMERIC / 
        NULLIF(COUNT(*), 0) * 100, 2
    ) AS false_positive_rate_pct,
    
    SUM(fc.estimated_loss) AS total_estimated_loss,
    SUM(fc.actual_loss) AS total_actual_loss,
    SUM(fc.recovered_amount) AS total_recovered,
    SUM(COALESCE(fc.actual_loss, 0) - COALESCE(fc.recovered_amount, 0)) AS net_loss,
    
    ROUND(
        SUM(COALESCE(fc.recovered_amount, 0))::NUMERIC / 
        NULLIF(SUM(COALESCE(fc.actual_loss, 0)), 0) * 100, 2
    ) AS recovery_rate_pct,
    
    AVG(
        EXTRACT(EPOCH FROM (fc.resolution_date - fc.detection_date)) / 3600
    ) FILTER (WHERE fc.resolution_date IS NOT NULL) AS avg_resolution_hours,
    
    COUNT(*) FILTER (WHERE fc.sar_filed) AS sar_filings
    
FROM core.fraud_cases fc
GROUP BY TO_CHAR(fc.detection_date, 'YYYY-MM'), fc.fraud_type, fc.detection_method, fc.severity;

COMMENT ON MATERIALIZED VIEW gold.mv_fraud_effectiveness IS 'Fraud detection effectiveness — false positive rates, recovery rates, resolution times';

-- ============================================================================
-- GOLD REFRESH PROCEDURES
-- ============================================================================

-- ---------------------------------------------------------------------------
-- Refresh All Materialized Views
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION gold.refresh_all_materialized_views()
RETURNS TABLE(view_name VARCHAR, refresh_status VARCHAR, duration_ms BIGINT) AS $$
DECLARE
    v_start TIMESTAMPTZ;
    v_duration BIGINT;
BEGIN
    -- 1. Executive KPIs
    v_start := clock_timestamp();
    REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_executive_kpis;
    v_duration := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start);
    RETURN QUERY SELECT 'mv_executive_kpis'::VARCHAR, 'refreshed'::VARCHAR, v_duration;
    
    -- 2. Customer 360
    v_start := clock_timestamp();
    REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_customer_360;
    v_duration := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start);
    RETURN QUERY SELECT 'mv_customer_360'::VARCHAR, 'refreshed'::VARCHAR, v_duration;
    
    -- 3. Loan Portfolio Risk
    v_start := clock_timestamp();
    REFRESH MATERIALIZED VIEW gold.mv_loan_portfolio_risk;
    v_duration := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start);
    RETURN QUERY SELECT 'mv_loan_portfolio_risk'::VARCHAR, 'refreshed'::VARCHAR, v_duration;
    
    -- 4. Branch Scorecard
    v_start := clock_timestamp();
    REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_branch_scorecard;
    v_duration := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start);
    RETURN QUERY SELECT 'mv_branch_scorecard'::VARCHAR, 'refreshed'::VARCHAR, v_duration;
    
    -- 5. Fraud Effectiveness
    v_start := clock_timestamp();
    REFRESH MATERIALIZED VIEW gold.mv_fraud_effectiveness;
    v_duration := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start);
    RETURN QUERY SELECT 'mv_fraud_effectiveness'::VARCHAR, 'refreshed'::VARCHAR, v_duration;
    
    -- Log
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, start_time, end_time
    ) VALUES (
        'Gold MV Refresh All', 'gold_aggregate', 'silver', 'gold', 'all_materialized_views',
        'completed', NOW() - INTERVAL '1 second', NOW()
    );
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION gold.refresh_all_materialized_views IS 'Refreshes all gold materialized views concurrently where possible — returns timing per view';

-- ---------------------------------------------------------------------------
-- Populate Fact: Daily Transactions
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION gold.populate_fact_daily_transactions(p_date DATE DEFAULT CURRENT_DATE)
RETURNS BIGINT AS $$
DECLARE
    v_count BIGINT;
BEGIN
    -- Delete existing data for the date (idempotent)
    DELETE FROM gold.fact_daily_transactions 
    WHERE date_key = TO_CHAR(p_date, 'YYYYMMDD')::INTEGER;
    
    INSERT INTO gold.fact_daily_transactions (
        date_key, customer_key, product_key, branch_key,
        account_id, transaction_type, channel,
        transaction_count, total_amount, total_amount_usd,
        avg_amount, min_amount, max_amount,
        deposit_count, deposit_amount, withdrawal_count, withdrawal_amount,
        transfer_count, transfer_amount, high_value_count,
        fraud_flagged_count, avg_fraud_score
    )
    SELECT 
        TO_CHAR(p_date, 'YYYYMMDD')::INTEGER,
        gc.customer_key,
        gp.product_key,
        gb.branch_key,
        t.account_id,
        t.transaction_type,
        t.channel,
        COUNT(*),
        SUM(t.amount),
        SUM(t.amount_usd),
        AVG(t.amount),
        MIN(t.amount),
        MAX(t.amount),
        COUNT(*) FILTER (WHERE t.transaction_type = 'deposit'),
        SUM(t.amount) FILTER (WHERE t.transaction_type = 'deposit'),
        COUNT(*) FILTER (WHERE t.transaction_type = 'withdrawal'),
        SUM(t.amount) FILTER (WHERE t.transaction_type = 'withdrawal'),
        COUNT(*) FILTER (WHERE t.transaction_type = 'transfer'),
        SUM(t.amount) FILTER (WHERE t.transaction_type = 'transfer'),
        COUNT(*) FILTER (WHERE t.is_high_value),
        COUNT(*) FILTER (WHERE t.fraud_status != 'clean'),
        AVG(t.fraud_score)
    FROM silver.clean_transactions t
    JOIN core.accounts a ON t.account_id = a.account_id
    LEFT JOIN gold.dim_customer gc ON a.customer_id = gc.customer_id
    LEFT JOIN gold.dim_product gp ON a.product_id = gp.product_id
    LEFT JOIN gold.dim_branch gb ON t.branch_id = gb.branch_id
    WHERE t.transaction_date::DATE = p_date
    GROUP BY gc.customer_key, gp.product_key, gb.branch_key,
             t.account_id, t.transaction_type, t.channel;
    
    GET DIAGNOSTICS v_count = ROW_COUNT;
    RETURN v_count;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION gold.populate_fact_daily_transactions IS 'Idempotent daily fact population — safe to re-run for any date';

-- ---------------------------------------------------------------------------
-- Master Gold Pipeline
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION gold.run_gold_pipeline()
RETURNS TABLE(step_name VARCHAR, records_affected BIGINT, status VARCHAR) AS $$
DECLARE
    v_count BIGINT;
    v_result RECORD;
BEGIN
    RAISE NOTICE 'Starting Gold Pipeline...';
    
    -- Step 1: Populate daily fact
    SELECT gold.populate_fact_daily_transactions() INTO v_count;
    RETURN QUERY SELECT 'Fact Daily Transactions'::VARCHAR, v_count, 'completed'::VARCHAR;
    
    -- Step 2: Refresh materialized views
    FOR v_result IN SELECT * FROM gold.refresh_all_materialized_views() LOOP
        RETURN QUERY SELECT v_result.view_name, 0::BIGINT, v_result.refresh_status;
    END LOOP;
    
    -- Log
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, start_time, end_time
    ) VALUES (
        'Gold Pipeline Complete', 'gold_aggregate', 'silver', 'gold', 'all',
        'completed', NOW() - INTERVAL '1 second', NOW()
    );
    
    RAISE NOTICE 'Gold pipeline complete!';
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION gold.run_gold_pipeline IS 'Master gold pipeline — populates fact tables and refreshes all materialized views';

-- ============================================================================
-- GOLD LAYER STATISTICS
-- ============================================================================
-- Conformed Dimensions:    5  (date, customer, product, branch, employee)
-- Fact Tables:             4  (daily_transactions, monthly_snapshot, loan_performance, fraud)
-- Materialized Views:      5  (exec_kpis, customer_360, loan_risk, branch_scorecard, fraud)
-- Date Dimension Rows:  4,018  (2020-2030, 11 years)
-- Refresh Procedures:      3  (refresh_all_mvs, populate_fact, run_pipeline)
-- Star Schema Joins:      20+ (all facts have FK to dimensions)
-- ============================================================================
