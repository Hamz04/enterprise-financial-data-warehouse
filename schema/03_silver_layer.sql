-- ============================================================================
-- SILVER LAYER — CLEANSED & TRANSFORMED DATA
-- ============================================================================
-- Purpose: Clean, deduplicate, conform, and enrich data from Bronze
-- Pattern: SCD Type-2 for dimensions, conformed data types, data quality scores
-- Features: Slowly Changing Dimensions, deduplication, quality framework
-- ============================================================================

-- ============================================================================
-- SILVER: DATA QUALITY SCORING TABLE
-- ============================================================================

CREATE TABLE silver.data_quality_scores (
    dq_score_id        BIGSERIAL PRIMARY KEY,
    table_name         VARCHAR(100) NOT NULL,
    record_id          BIGINT NOT NULL,
    batch_id           VARCHAR(50),
    completeness_score NUMERIC(5,4) NOT NULL DEFAULT 0,  -- % of non-null required fields
    accuracy_score     NUMERIC(5,4) NOT NULL DEFAULT 0,  -- % passing format/range checks
    consistency_score  NUMERIC(5,4) NOT NULL DEFAULT 0,  -- % matching cross-table refs
    timeliness_score   NUMERIC(5,4) NOT NULL DEFAULT 0,  -- Freshness of data
    overall_score      NUMERIC(5,4) GENERATED ALWAYS AS (
        (completeness_score * 0.30 + accuracy_score * 0.30 + 
         consistency_score * 0.25 + timeliness_score * 0.15)
    ) STORED,
    quality_tier        VARCHAR(10) GENERATED ALWAYS AS (
        CASE 
            WHEN (completeness_score * 0.30 + accuracy_score * 0.30 + 
                  consistency_score * 0.25 + timeliness_score * 0.15) >= 0.95 THEN 'GOLD'
            WHEN (completeness_score * 0.30 + accuracy_score * 0.30 + 
                  consistency_score * 0.25 + timeliness_score * 0.15) >= 0.80 THEN 'SILVER'
            WHEN (completeness_score * 0.30 + accuracy_score * 0.30 + 
                  consistency_score * 0.25 + timeliness_score * 0.15) >= 0.60 THEN 'BRONZE'
            ELSE 'REJECT'
        END
    ) STORED,
    issues_found       TEXT[],
    scored_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_dq_scores_table ON silver.data_quality_scores(table_name, record_id);
CREATE INDEX idx_dq_scores_tier ON silver.data_quality_scores(quality_tier);
CREATE INDEX idx_dq_scores_overall ON silver.data_quality_scores(overall_score);

COMMENT ON TABLE silver.data_quality_scores IS 'Multi-dimensional data quality scoring with auto-calculated tiers (GOLD/SILVER/BRONZE/REJECT)';

-- ============================================================================
-- SILVER: SCD TYPE-2 CUSTOMER DIMENSION
-- ============================================================================

CREATE TABLE silver.dim_customer_scd2 (
    customer_sk        BIGSERIAL PRIMARY KEY,  -- Surrogate key
    customer_id        INTEGER NOT NULL,        -- Natural key from core
    customer_code      VARCHAR(20) NOT NULL,
    customer_type      VARCHAR(20) NOT NULL,
    full_name          VARCHAR(300),
    business_name      VARCHAR(255),
    email              VARCHAR(255),
    phone_primary      VARCHAR(20),
    city               VARCHAR(100),
    state_province     VARCHAR(100),
    postal_code        VARCHAR(20),
    country_code       CHAR(2),
    primary_branch_id  INTEGER,
    risk_rating        VARCHAR(20),
    kyc_verified       BOOLEAN,
    aml_flag           BOOLEAN,
    segment            VARCHAR(50),
    total_relationship_value NUMERIC(18,2),
    
    -- SCD Type-2 columns
    effective_date     DATE NOT NULL,
    expiry_date        DATE NOT NULL DEFAULT '9999-12-31',
    is_current         BOOLEAN NOT NULL DEFAULT TRUE,
    version_number     INTEGER NOT NULL DEFAULT 1,
    row_hash           VARCHAR(64) NOT NULL,  -- MD5 hash for change detection
    
    source_system      VARCHAR(100) NOT NULL DEFAULT 'core_banking',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX idx_dim_customer_current ON silver.dim_customer_scd2(customer_id) WHERE is_current = TRUE;
CREATE INDEX idx_dim_customer_history ON silver.dim_customer_scd2(customer_id, effective_date DESC);
CREATE INDEX idx_dim_customer_hash ON silver.dim_customer_scd2(row_hash);

COMMENT ON TABLE silver.dim_customer_scd2 IS 'SCD Type-2 customer dimension — preserves full history of every customer attribute change';

-- ============================================================================
-- SILVER: SCD TYPE-2 ACCOUNT DIMENSION
-- ============================================================================

CREATE TABLE silver.dim_account_scd2 (
    account_sk         BIGSERIAL PRIMARY KEY,
    account_id         INTEGER NOT NULL,
    account_number     VARCHAR(20) NOT NULL,
    customer_id        INTEGER NOT NULL,
    product_id         INTEGER NOT NULL,
    product_name       VARCHAR(200),
    product_category   VARCHAR(50),
    branch_id          INTEGER NOT NULL,
    branch_name        VARCHAR(200),
    account_status     VARCHAR(20),
    current_balance    NUMERIC(18,2),
    interest_rate      NUMERIC(8,6),
    overdraft_limit    NUMERIC(18,2),
    currency_code      CHAR(3),
    
    -- SCD Type-2 columns
    effective_date     DATE NOT NULL,
    expiry_date        DATE NOT NULL DEFAULT '9999-12-31',
    is_current         BOOLEAN NOT NULL DEFAULT TRUE,
    version_number     INTEGER NOT NULL DEFAULT 1,
    row_hash           VARCHAR(64) NOT NULL,
    
    source_system      VARCHAR(100) NOT NULL DEFAULT 'core_banking',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX idx_dim_account_current ON silver.dim_account_scd2(account_id) WHERE is_current = TRUE;
CREATE INDEX idx_dim_account_history ON silver.dim_account_scd2(account_id, effective_date DESC);

COMMENT ON TABLE silver.dim_account_scd2 IS 'SCD Type-2 account dimension — tracks balance, status, and rate changes over time';

-- ============================================================================
-- SILVER: CLEANSED TRANSACTIONS
-- ============================================================================

CREATE TABLE silver.clean_transactions (
    transaction_sk     BIGSERIAL PRIMARY KEY,
    source_transaction_id VARCHAR(50),
    transaction_ref    VARCHAR(36),
    account_id         INTEGER NOT NULL,
    customer_id        INTEGER,  -- Denormalized for query performance
    transaction_type   VARCHAR(20) NOT NULL,
    amount             NUMERIC(18,2) NOT NULL,
    amount_usd         NUMERIC(18,2) NOT NULL,
    currency_code      CHAR(3) NOT NULL DEFAULT 'USD',
    exchange_rate      NUMERIC(12,6) DEFAULT 1.0,
    running_balance    NUMERIC(18,2),
    transaction_date   TIMESTAMPTZ NOT NULL,
    posted_date        DATE,
    transaction_year   INTEGER GENERATED ALWAYS AS (EXTRACT(YEAR FROM transaction_date)::INTEGER) STORED,
    transaction_month  INTEGER GENERATED ALWAYS AS (EXTRACT(MONTH FROM transaction_date)::INTEGER) STORED,
    transaction_dow    INTEGER GENERATED ALWAYS AS (EXTRACT(DOW FROM transaction_date)::INTEGER) STORED,
    transaction_hour   INTEGER GENERATED ALWAYS AS (EXTRACT(HOUR FROM transaction_date)::INTEGER) STORED,
    is_weekend         BOOLEAN GENERATED ALWAYS AS (EXTRACT(DOW FROM transaction_date) IN (0, 6)) STORED,
    is_business_hours  BOOLEAN GENERATED ALWAYS AS (
        EXTRACT(HOUR FROM transaction_date) BETWEEN 9 AND 17 
        AND EXTRACT(DOW FROM transaction_date) NOT IN (0, 6)
    ) STORED,
    description        VARCHAR(500),
    category           VARCHAR(100),
    channel            VARCHAR(20) NOT NULL,
    merchant_name      VARCHAR(255),
    merchant_name_clean VARCHAR(255),  -- Standardized merchant name
    merchant_category  VARCHAR(100),
    counterparty_account_id INTEGER,
    branch_id          INTEGER,
    is_recurring       BOOLEAN DEFAULT FALSE,
    is_reversed        BOOLEAN DEFAULT FALSE,
    fraud_status       VARCHAR(20) DEFAULT 'clean',
    fraud_score        NUMERIC(5,4) DEFAULT 0,
    ip_address         INET,
    geo_latitude       NUMERIC(10,7),
    geo_longitude      NUMERIC(10,7),
    
    -- Enrichment fields
    is_high_value      BOOLEAN GENERATED ALWAYS AS (amount > 10000) STORED,
    is_micro_transaction BOOLEAN GENERATED ALWAYS AS (amount < 1.00) STORED,
    amount_bucket      VARCHAR(20) GENERATED ALWAYS AS (
        CASE 
            WHEN amount < 10 THEN 'micro'
            WHEN amount < 100 THEN 'small'
            WHEN amount < 1000 THEN 'medium'
            WHEN amount < 10000 THEN 'large'
            WHEN amount < 100000 THEN 'very_large'
            ELSE 'mega'
        END
    ) STORED,
    
    dq_score           NUMERIC(5,4),
    batch_id           VARCHAR(50),
    source_system      VARCHAR(100) DEFAULT 'core_banking',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_silver_txn_account ON silver.clean_transactions(account_id, transaction_date DESC);
CREATE INDEX idx_silver_txn_customer ON silver.clean_transactions(customer_id, transaction_date DESC);
CREATE INDEX idx_silver_txn_type ON silver.clean_transactions(transaction_type);
CREATE INDEX idx_silver_txn_year_month ON silver.clean_transactions(transaction_year, transaction_month);
CREATE INDEX idx_silver_txn_bucket ON silver.clean_transactions(amount_bucket);
CREATE INDEX idx_silver_txn_high_value ON silver.clean_transactions(amount DESC) WHERE is_high_value = TRUE;
CREATE INDEX idx_silver_txn_fraud ON silver.clean_transactions(fraud_score DESC) WHERE fraud_status != 'clean';

COMMENT ON TABLE silver.clean_transactions IS 'Cleansed transactions with time decomposition, amount bucketing, and merchant standardization';

-- ============================================================================
-- SILVER: CLEANSED LOANS
-- ============================================================================

CREATE TABLE silver.clean_loans (
    loan_sk            BIGSERIAL PRIMARY KEY,
    loan_id            INTEGER NOT NULL,
    loan_number        VARCHAR(20) NOT NULL,
    customer_id        INTEGER NOT NULL,
    account_id         INTEGER NOT NULL,
    product_id         INTEGER NOT NULL,
    product_name       VARCHAR(200),
    branch_id          INTEGER NOT NULL,
    loan_officer_id    INTEGER NOT NULL,
    loan_status        VARCHAR(20) NOT NULL,
    loan_amount        NUMERIC(18,2) NOT NULL,
    disbursed_amount   NUMERIC(18,2),
    outstanding_balance NUMERIC(18,2),
    interest_rate      NUMERIC(8,6) NOT NULL,
    rate_type          VARCHAR(20) NOT NULL,
    term_months        INTEGER NOT NULL,
    monthly_payment    NUMERIC(12,2),
    origination_date   DATE NOT NULL,
    maturity_date      DATE NOT NULL,
    days_past_due      INTEGER DEFAULT 0,
    
    -- Enrichment
    loan_age_months    INTEGER,
    remaining_months   INTEGER,
    pct_paid           NUMERIC(6,4),
    delinquency_bucket VARCHAR(20) GENERATED ALWAYS AS (
        CASE 
            WHEN days_past_due = 0 THEN 'current'
            WHEN days_past_due <= 30 THEN '1-30_dpd'
            WHEN days_past_due <= 60 THEN '31-60_dpd'
            WHEN days_past_due <= 90 THEN '61-90_dpd'
            WHEN days_past_due <= 180 THEN '91-180_dpd'
            ELSE '180+_dpd'
        END
    ) STORED,
    is_delinquent      BOOLEAN GENERATED ALWAYS AS (days_past_due > 0) STORED,
    is_severely_delinquent BOOLEAN GENERATED ALWAYS AS (days_past_due > 90) STORED,
    
    collateral_type    VARCHAR(100),
    collateral_value   NUMERIC(18,2),
    ltv_ratio          NUMERIC(6,4),
    dti_ratio          NUMERIC(6,4),
    credit_score_at_origination INTEGER,
    risk_grade         CHAR(2),
    provision_amount   NUMERIC(18,2) DEFAULT 0,
    
    dq_score           NUMERIC(5,4),
    batch_id           VARCHAR(50),
    source_system      VARCHAR(100) DEFAULT 'core_banking',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_silver_loans_customer ON silver.clean_loans(customer_id);
CREATE INDEX idx_silver_loans_status ON silver.clean_loans(loan_status);
CREATE INDEX idx_silver_loans_delinquency ON silver.clean_loans(delinquency_bucket);
CREATE INDEX idx_silver_loans_risk ON silver.clean_loans(risk_grade);

COMMENT ON TABLE silver.clean_loans IS 'Cleansed loan data with delinquency bucketing and risk enrichment';

-- ============================================================================
-- SILVER: CLEANSED WIRE TRANSFERS
-- ============================================================================

CREATE TABLE silver.clean_wire_transfers (
    wire_sk            BIGSERIAL PRIMARY KEY,
    wire_id            INTEGER,
    wire_reference     VARCHAR(36) NOT NULL,
    originator_account_id INTEGER NOT NULL,
    originator_customer_id INTEGER,
    beneficiary_name   VARCHAR(255) NOT NULL,
    beneficiary_name_clean VARCHAR(255),  -- Standardized
    beneficiary_account VARCHAR(34),
    beneficiary_bank   VARCHAR(255),
    beneficiary_swift  VARCHAR(11),
    beneficiary_country CHAR(2),
    amount             NUMERIC(18,2) NOT NULL,
    amount_usd         NUMERIC(18,2),
    currency_code      CHAR(3) NOT NULL DEFAULT 'USD',
    purpose            VARCHAR(500),
    wire_type          VARCHAR(20) NOT NULL,
    status             VARCHAR(20) NOT NULL,
    ofac_screened      BOOLEAN DEFAULT FALSE,
    ofac_result        VARCHAR(20),
    initiated_date     TIMESTAMPTZ NOT NULL,
    completed_date     TIMESTAMPTZ,
    fee_amount         NUMERIC(10,2) DEFAULT 0,
    
    -- Enrichment
    is_high_risk_country BOOLEAN DEFAULT FALSE,
    is_ctr_reportable  BOOLEAN GENERATED ALWAYS AS (amount >= 10000) STORED,
    processing_hours   NUMERIC(10,2),
    
    dq_score           NUMERIC(5,4),
    batch_id           VARCHAR(50),
    source_system      VARCHAR(100) DEFAULT 'wire_system',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE silver.clean_wire_transfers IS 'Cleansed wire transfers with CTR flagging and high-risk country detection';

-- ============================================================================
-- ETL: BRONZE -> SILVER TRANSFORMATION PROCEDURES
-- ============================================================================

-- ---------------------------------------------------------------------------
-- SCD TYPE-2 MERGE: Customers
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.merge_dim_customer_scd2()
RETURNS TABLE(inserted BIGINT, updated BIGINT, unchanged BIGINT) AS $$
DECLARE
    v_inserted BIGINT := 0;
    v_updated BIGINT := 0;
    v_unchanged BIGINT := 0;
    v_record RECORD;
    v_new_hash VARCHAR(64);
    v_existing_hash VARCHAR(64);
BEGIN
    FOR v_record IN 
        SELECT 
            c.customer_id,
            c.customer_code,
            c.customer_type,
            CASE 
                WHEN c.customer_type = 'individual' 
                THEN TRIM(c.first_name || ' ' || c.last_name)
                ELSE NULL
            END AS full_name,
            c.business_name,
            c.email,
            c.phone_primary,
            c.city,
            c.state_province,
            c.postal_code,
            c.country_code,
            c.primary_branch_id,
            c.risk_rating::TEXT AS risk_rating,
            c.kyc_verified,
            c.aml_flag,
            c.segment,
            c.total_relationship_value
        FROM core.customers c
    LOOP
        -- Generate hash of trackable fields
        v_new_hash := MD5(
            COALESCE(v_record.customer_type, '') || '|' ||
            COALESCE(v_record.full_name, '') || '|' ||
            COALESCE(v_record.business_name, '') || '|' ||
            COALESCE(v_record.email, '') || '|' ||
            COALESCE(v_record.phone_primary, '') || '|' ||
            COALESCE(v_record.city, '') || '|' ||
            COALESCE(v_record.state_province, '') || '|' ||
            COALESCE(v_record.risk_rating, '') || '|' ||
            COALESCE(v_record.kyc_verified::TEXT, '') || '|' ||
            COALESCE(v_record.aml_flag::TEXT, '') || '|' ||
            COALESCE(v_record.segment, '') || '|' ||
            COALESCE(v_record.total_relationship_value::TEXT, '')
        );
        
        -- Check if customer exists in SCD2
        SELECT row_hash INTO v_existing_hash
        FROM silver.dim_customer_scd2
        WHERE customer_id = v_record.customer_id AND is_current = TRUE;
        
        IF NOT FOUND THEN
            -- NEW RECORD: Insert first version
            INSERT INTO silver.dim_customer_scd2 (
                customer_id, customer_code, customer_type, full_name, business_name,
                email, phone_primary, city, state_province, postal_code, country_code,
                primary_branch_id, risk_rating, kyc_verified, aml_flag, segment,
                total_relationship_value, effective_date, is_current, version_number, row_hash
            ) VALUES (
                v_record.customer_id, v_record.customer_code, v_record.customer_type,
                v_record.full_name, v_record.business_name, v_record.email,
                v_record.phone_primary, v_record.city, v_record.state_province,
                v_record.postal_code, v_record.country_code, v_record.primary_branch_id,
                v_record.risk_rating, v_record.kyc_verified, v_record.aml_flag,
                v_record.segment, v_record.total_relationship_value,
                CURRENT_DATE, TRUE, 1, v_new_hash
            );
            v_inserted := v_inserted + 1;
            
        ELSIF v_existing_hash != v_new_hash THEN
            -- CHANGED: Expire current record and insert new version
            UPDATE silver.dim_customer_scd2
            SET expiry_date = CURRENT_DATE - 1,
                is_current = FALSE,
                updated_at = NOW()
            WHERE customer_id = v_record.customer_id AND is_current = TRUE;
            
            INSERT INTO silver.dim_customer_scd2 (
                customer_id, customer_code, customer_type, full_name, business_name,
                email, phone_primary, city, state_province, postal_code, country_code,
                primary_branch_id, risk_rating, kyc_verified, aml_flag, segment,
                total_relationship_value, effective_date, is_current, version_number, row_hash
            ) VALUES (
                v_record.customer_id, v_record.customer_code, v_record.customer_type,
                v_record.full_name, v_record.business_name, v_record.email,
                v_record.phone_primary, v_record.city, v_record.state_province,
                v_record.postal_code, v_record.country_code, v_record.primary_branch_id,
                v_record.risk_rating, v_record.kyc_verified, v_record.aml_flag,
                v_record.segment, v_record.total_relationship_value,
                CURRENT_DATE, TRUE,
                (SELECT COALESCE(MAX(version_number), 0) + 1 
                 FROM silver.dim_customer_scd2 
                 WHERE customer_id = v_record.customer_id),
                v_new_hash
            );
            v_updated := v_updated + 1;
            
        ELSE
            -- NO CHANGE
            v_unchanged := v_unchanged + 1;
        END IF;
    END LOOP;
    
    -- Log ETL job
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, records_read, records_written, start_time, end_time
    ) VALUES (
        'SCD2 Customer Merge', 'silver_transform', 'core_banking', 'silver', 'dim_customer_scd2',
        'completed', v_inserted + v_updated + v_unchanged, v_inserted + v_updated,
        NOW() - INTERVAL '1 second', NOW()
    );
    
    RETURN QUERY SELECT v_inserted, v_updated, v_unchanged;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.merge_dim_customer_scd2 IS 'SCD Type-2 merge for customer dimension — detects changes via MD5 hash comparison';

-- ---------------------------------------------------------------------------
-- SCD TYPE-2 MERGE: Accounts
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.merge_dim_account_scd2()
RETURNS TABLE(inserted BIGINT, updated BIGINT, unchanged BIGINT) AS $$
DECLARE
    v_inserted BIGINT := 0;
    v_updated BIGINT := 0;
    v_unchanged BIGINT := 0;
    v_record RECORD;
    v_new_hash VARCHAR(64);
    v_existing_hash VARCHAR(64);
BEGIN
    FOR v_record IN 
        SELECT 
            a.account_id,
            a.account_number,
            a.customer_id,
            a.product_id,
            p.product_name,
            p.product_category,
            a.branch_id,
            b.branch_name,
            a.account_status::TEXT AS account_status,
            a.current_balance,
            a.interest_rate,
            a.overdraft_limit,
            a.currency_code
        FROM core.accounts a
        JOIN core.products p ON a.product_id = p.product_id
        JOIN core.branches b ON a.branch_id = b.branch_id
    LOOP
        v_new_hash := MD5(
            COALESCE(v_record.account_status, '') || '|' ||
            COALESCE(v_record.current_balance::TEXT, '') || '|' ||
            COALESCE(v_record.interest_rate::TEXT, '') || '|' ||
            COALESCE(v_record.overdraft_limit::TEXT, '') || '|' ||
            COALESCE(v_record.product_name, '') || '|' ||
            COALESCE(v_record.branch_name, '')
        );
        
        SELECT row_hash INTO v_existing_hash
        FROM silver.dim_account_scd2
        WHERE account_id = v_record.account_id AND is_current = TRUE;
        
        IF NOT FOUND THEN
            INSERT INTO silver.dim_account_scd2 (
                account_id, account_number, customer_id, product_id, product_name,
                product_category, branch_id, branch_name, account_status,
                current_balance, interest_rate, overdraft_limit, currency_code,
                effective_date, is_current, version_number, row_hash
            ) VALUES (
                v_record.account_id, v_record.account_number, v_record.customer_id,
                v_record.product_id, v_record.product_name, v_record.product_category,
                v_record.branch_id, v_record.branch_name, v_record.account_status,
                v_record.current_balance, v_record.interest_rate, v_record.overdraft_limit,
                v_record.currency_code, CURRENT_DATE, TRUE, 1, v_new_hash
            );
            v_inserted := v_inserted + 1;
            
        ELSIF v_existing_hash != v_new_hash THEN
            UPDATE silver.dim_account_scd2
            SET expiry_date = CURRENT_DATE - 1, is_current = FALSE, updated_at = NOW()
            WHERE account_id = v_record.account_id AND is_current = TRUE;
            
            INSERT INTO silver.dim_account_scd2 (
                account_id, account_number, customer_id, product_id, product_name,
                product_category, branch_id, branch_name, account_status,
                current_balance, interest_rate, overdraft_limit, currency_code,
                effective_date, is_current, version_number, row_hash
            ) VALUES (
                v_record.account_id, v_record.account_number, v_record.customer_id,
                v_record.product_id, v_record.product_name, v_record.product_category,
                v_record.branch_id, v_record.branch_name, v_record.account_status,
                v_record.current_balance, v_record.interest_rate, v_record.overdraft_limit,
                v_record.currency_code, CURRENT_DATE, TRUE,
                (SELECT COALESCE(MAX(version_number), 0) + 1 
                 FROM silver.dim_account_scd2 WHERE account_id = v_record.account_id),
                v_new_hash
            );
            v_updated := v_updated + 1;
        ELSE
            v_unchanged := v_unchanged + 1;
        END IF;
    END LOOP;
    
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, records_read, records_written, start_time, end_time
    ) VALUES (
        'SCD2 Account Merge', 'silver_transform', 'core_banking', 'silver', 'dim_account_scd2',
        'completed', v_inserted + v_updated + v_unchanged, v_inserted + v_updated,
        NOW() - INTERVAL '1 second', NOW()
    );
    
    RETURN QUERY SELECT v_inserted, v_updated, v_unchanged;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.merge_dim_account_scd2 IS 'SCD Type-2 merge for account dimension with denormalized product and branch info';

-- ---------------------------------------------------------------------------
-- ETL: Transform Bronze Transactions -> Silver
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.transform_transactions(p_batch_id VARCHAR DEFAULT NULL)
RETURNS TABLE(processed BIGINT, loaded BIGINT, skipped BIGINT) AS $$
DECLARE
    v_processed BIGINT := 0;
    v_loaded BIGINT := 0;
    v_skipped BIGINT := 0;
BEGIN
    -- Insert validated bronze records into silver with transformations
    WITH transformed AS (
        INSERT INTO silver.clean_transactions (
            source_transaction_id, account_id, customer_id, transaction_type,
            amount, amount_usd, currency_code, exchange_rate,
            transaction_date, posted_date, description, category,
            channel, merchant_name, merchant_name_clean, merchant_category,
            counterparty_account_id, branch_id, is_recurring, fraud_status,
            fraud_score, ip_address, geo_latitude, geo_longitude,
            batch_id, source_system
        )
        SELECT 
            rt.source_transaction_id,
            a.account_id,
            a.customer_id,
            rt.transaction_type::core.transaction_type::TEXT,
            rt.amount::NUMERIC(18,2),
            rt.amount::NUMERIC(18,2) * COALESCE(
                CASE WHEN rt.currency_code = 'USD' THEN 1.0
                     WHEN rt.currency_code = 'EUR' THEN 1.08
                     WHEN rt.currency_code = 'GBP' THEN 1.27
                     WHEN rt.currency_code = 'JPY' THEN 0.0067
                     ELSE 1.0
                END, 1.0
            ),
            COALESCE(rt.currency_code, 'USD'),
            CASE WHEN rt.currency_code = 'USD' THEN 1.0
                 WHEN rt.currency_code = 'EUR' THEN 1.08
                 WHEN rt.currency_code = 'GBP' THEN 1.27
                 WHEN rt.currency_code = 'JPY' THEN 0.0067
                 ELSE 1.0
            END,
            rt.transaction_date::TIMESTAMPTZ,
            rt.posted_date::DATE,
            TRIM(rt.description),
            UPPER(TRIM(rt.category)),
            rt.channel,
            TRIM(rt.merchant_name),
            -- Merchant name standardization
            UPPER(TRIM(
                REGEXP_REPLACE(
                    REGEXP_REPLACE(rt.merchant_name, '\s+', ' ', 'g'),
                    '#[0-9]+$', '', 'g'
                )
            )),
            UPPER(TRIM(rt.merchant_category)),
            ca.account_id,
            b.branch_id,
            COALESCE(rt.is_recurring, 'false')::BOOLEAN,
            'clean',
            0,
            CASE WHEN rt.ip_address IS NOT NULL THEN rt.ip_address::INET ELSE NULL END,
            CASE WHEN rt.geo_latitude IS NOT NULL THEN rt.geo_latitude::NUMERIC(10,7) ELSE NULL END,
            CASE WHEN rt.geo_longitude IS NOT NULL THEN rt.geo_longitude::NUMERIC(10,7) ELSE NULL END,
            rt.batch_id,
            rt.source_system
        FROM bronze.raw_transactions rt
        JOIN core.accounts a ON rt.account_number = a.account_number
        LEFT JOIN core.accounts ca ON rt.counterparty_account = ca.account_number
        LEFT JOIN core.branches b ON rt.branch_code = b.branch_code
        WHERE rt.is_valid = TRUE
          AND rt.loaded_to_silver = FALSE
          AND (p_batch_id IS NULL OR rt.batch_id = p_batch_id)
        RETURNING 1
    )
    SELECT COUNT(*) INTO v_loaded FROM transformed;
    
    -- Mark bronze records as loaded
    UPDATE bronze.raw_transactions
    SET loaded_to_silver = TRUE, loaded_at = NOW()
    WHERE is_valid = TRUE
      AND loaded_to_silver = FALSE
      AND (p_batch_id IS NULL OR batch_id = p_batch_id);
    
    -- Count skipped (invalid) records
    SELECT COUNT(*) INTO v_skipped
    FROM bronze.raw_transactions
    WHERE is_valid = FALSE
      AND (p_batch_id IS NULL OR batch_id = p_batch_id);
    
    v_processed := v_loaded + v_skipped;
    
    -- Log ETL job
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, records_read, records_written, records_rejected, start_time, end_time
    ) VALUES (
        'Silver Transaction Transform', 'silver_transform', 'bronze', 'silver', 'clean_transactions',
        'completed', v_processed, v_loaded, v_skipped, NOW() - INTERVAL '1 second', NOW()
    );
    
    RETURN QUERY SELECT v_processed, v_loaded, v_skipped;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.transform_transactions IS 'Transforms bronze transactions to silver with currency conversion, merchant standardization, and time decomposition';

-- ---------------------------------------------------------------------------
-- ETL: Transform Bronze Loans -> Silver
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.transform_loans(p_batch_id VARCHAR DEFAULT NULL)
RETURNS TABLE(processed BIGINT, loaded BIGINT, skipped BIGINT) AS $$
DECLARE
    v_processed BIGINT := 0;
    v_loaded BIGINT := 0;
    v_skipped BIGINT := 0;
BEGIN
    WITH transformed AS (
        INSERT INTO silver.clean_loans (
            loan_id, loan_number, customer_id, account_id, product_id, product_name,
            branch_id, loan_officer_id, loan_status, loan_amount, disbursed_amount,
            outstanding_balance, interest_rate, rate_type, term_months, monthly_payment,
            origination_date, maturity_date, days_past_due, loan_age_months,
            remaining_months, pct_paid, collateral_type, collateral_value,
            ltv_ratio, dti_ratio, credit_score_at_origination, risk_grade,
            provision_amount, batch_id, source_system
        )
        SELECT 
            l.loan_id,
            l.loan_number,
            l.customer_id,
            l.account_id,
            l.product_id,
            p.product_name,
            l.branch_id,
            l.loan_officer_id,
            l.loan_status::TEXT,
            l.loan_amount,
            l.disbursed_amount,
            l.outstanding_balance,
            l.interest_rate,
            l.rate_type,
            l.term_months,
            l.monthly_payment,
            l.origination_date,
            l.maturity_date,
            l.days_past_due,
            -- Enrichment: loan age in months
            EXTRACT(YEAR FROM AGE(CURRENT_DATE, l.origination_date)) * 12 +
            EXTRACT(MONTH FROM AGE(CURRENT_DATE, l.origination_date)),
            -- Enrichment: remaining months
            GREATEST(0, 
                EXTRACT(YEAR FROM AGE(l.maturity_date, CURRENT_DATE)) * 12 +
                EXTRACT(MONTH FROM AGE(l.maturity_date, CURRENT_DATE))
            )::INTEGER,
            -- Enrichment: percent paid
            CASE WHEN l.loan_amount > 0 
                 THEN ROUND((l.loan_amount - COALESCE(l.outstanding_balance, 0)) / l.loan_amount, 4)
                 ELSE 0 END,
            l.collateral_type,
            l.collateral_value,
            l.ltv_ratio,
            l.dti_ratio,
            l.credit_score_at_origination,
            l.risk_grade,
            l.provision_amount,
            NULL,
            'core_banking'
        FROM core.loans l
        JOIN core.products p ON l.product_id = p.product_id
        WHERE NOT EXISTS (
            SELECT 1 FROM silver.clean_loans sl WHERE sl.loan_id = l.loan_id
        )
        RETURNING 1
    )
    SELECT COUNT(*) INTO v_loaded FROM transformed;
    
    v_processed := v_loaded;
    
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, records_read, records_written, start_time, end_time
    ) VALUES (
        'Silver Loan Transform', 'silver_transform', 'core_banking', 'silver', 'clean_loans',
        'completed', v_processed, v_loaded, NOW() - INTERVAL '1 second', NOW()
    );
    
    RETURN QUERY SELECT v_processed, v_loaded, v_skipped;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.transform_loans IS 'Transforms core loans to silver with age calculation, payment progress, and delinquency bucketing';

-- ---------------------------------------------------------------------------
-- DEDUPLICATION PROCEDURE
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.deduplicate_transactions()
RETURNS TABLE(duplicates_found BIGINT, duplicates_removed BIGINT) AS $$
DECLARE
    v_found BIGINT;
    v_removed BIGINT;
BEGIN
    -- Identify duplicates using composite key
    CREATE TEMP TABLE dup_transactions AS
    SELECT transaction_sk,
           ROW_NUMBER() OVER (
               PARTITION BY account_id, transaction_type, amount, transaction_date, 
                            COALESCE(merchant_name, ''), COALESCE(description, '')
               ORDER BY transaction_sk ASC  -- Keep earliest
           ) AS rn
    FROM silver.clean_transactions;
    
    SELECT COUNT(*) INTO v_found FROM dup_transactions WHERE rn > 1;
    
    -- Remove duplicates (keep first occurrence)
    DELETE FROM silver.clean_transactions
    WHERE transaction_sk IN (
        SELECT transaction_sk FROM dup_transactions WHERE rn > 1
    );
    
    GET DIAGNOSTICS v_removed = ROW_COUNT;
    
    DROP TABLE IF EXISTS dup_transactions;
    
    -- Log
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, records_read, records_rejected, start_time, end_time
    ) VALUES (
        'Silver Transaction Dedup', 'data_quality', 'silver', 'silver', 'clean_transactions',
        'completed', v_found, v_removed, NOW() - INTERVAL '1 second', NOW()
    );
    
    RETURN QUERY SELECT v_found, v_removed;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.deduplicate_transactions IS 'Removes exact duplicate transactions using composite key matching';

-- ---------------------------------------------------------------------------
-- DATA QUALITY SCORING PROCEDURE
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.score_data_quality_transactions()
RETURNS TABLE(total_scored BIGINT, avg_score NUMERIC) AS $$
DECLARE
    v_total BIGINT := 0;
    v_avg NUMERIC;
BEGIN
    INSERT INTO silver.data_quality_scores (
        table_name, record_id, completeness_score, accuracy_score,
        consistency_score, timeliness_score, issues_found
    )
    SELECT 
        'silver.clean_transactions',
        t.transaction_sk,
        -- Completeness: check key fields for NULLs
        (
            (CASE WHEN t.account_id IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.transaction_type IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.amount IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.transaction_date IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.channel IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.description IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.category IS NOT NULL THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.customer_id IS NOT NULL THEN 1.0 ELSE 0.0 END
            ) / 8.0
        )::NUMERIC(5,4),
        -- Accuracy: format and range checks
        (
            (CASE WHEN t.amount > 0 AND t.amount < 10000000 THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.transaction_date <= NOW() THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.currency_code IN ('USD', 'EUR', 'GBP', 'JPY', 'CAD', 'AUD', 'CHF') THEN 1.0 ELSE 0.5 END +
             CASE WHEN t.fraud_score >= 0 AND t.fraud_score <= 1 THEN 1.0 ELSE 0.0 END
            ) / 4.0
        )::NUMERIC(5,4),
        -- Consistency: cross-reference checks
        (
            (CASE WHEN EXISTS (SELECT 1 FROM core.accounts a WHERE a.account_id = t.account_id) THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.customer_id IS NULL OR EXISTS (SELECT 1 FROM core.customers c WHERE c.customer_id = t.customer_id) THEN 1.0 ELSE 0.0 END +
             CASE WHEN t.branch_id IS NULL OR EXISTS (SELECT 1 FROM core.branches b WHERE b.branch_id = t.branch_id) THEN 1.0 ELSE 0.0 END
            ) / 3.0
        )::NUMERIC(5,4),
        -- Timeliness: how fresh is the data
        (
            CASE 
                WHEN t.transaction_date >= NOW() - INTERVAL '1 day' THEN 1.0
                WHEN t.transaction_date >= NOW() - INTERVAL '7 days' THEN 0.9
                WHEN t.transaction_date >= NOW() - INTERVAL '30 days' THEN 0.7
                WHEN t.transaction_date >= NOW() - INTERVAL '90 days' THEN 0.5
                ELSE 0.3
            END
        )::NUMERIC(5,4),
        -- Collect issues
        ARRAY_REMOVE(ARRAY[
            CASE WHEN t.description IS NULL THEN 'missing_description' END,
            CASE WHEN t.category IS NULL THEN 'missing_category' END,
            CASE WHEN t.customer_id IS NULL THEN 'missing_customer_id' END,
            CASE WHEN t.merchant_name IS NOT NULL AND t.merchant_name_clean IS NULL THEN 'unstandardized_merchant' END,
            CASE WHEN t.geo_latitude IS NULL AND t.channel IN ('atm', 'pos', 'branch') THEN 'missing_geolocation' END
        ], NULL)
    FROM silver.clean_transactions t
    WHERE NOT EXISTS (
        SELECT 1 FROM silver.data_quality_scores dq 
        WHERE dq.table_name = 'silver.clean_transactions' AND dq.record_id = t.transaction_sk
    );
    
    GET DIAGNOSTICS v_total = ROW_COUNT;
    
    SELECT AVG(overall_score) INTO v_avg
    FROM silver.data_quality_scores
    WHERE table_name = 'silver.clean_transactions';
    
    RETURN QUERY SELECT v_total, COALESCE(v_avg, 0::NUMERIC);
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.score_data_quality_transactions IS 'Scores transactions on 4 dimensions: completeness, accuracy, consistency, timeliness';

-- ---------------------------------------------------------------------------
-- MASTER SILVER ETL ORCHESTRATOR
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION silver.run_silver_pipeline()
RETURNS TABLE(
    step_name VARCHAR,
    records_processed BIGINT,
    status VARCHAR
) AS $$
DECLARE
    v_result RECORD;
BEGIN
    -- Step 1: SCD2 Customer Dimension
    RAISE NOTICE 'Step 1: Merging Customer SCD2...';
    SELECT * INTO v_result FROM silver.merge_dim_customer_scd2();
    RETURN QUERY SELECT 'SCD2 Customers'::VARCHAR, 
        (v_result.inserted + v_result.updated)::BIGINT, 'completed'::VARCHAR;
    
    -- Step 2: SCD2 Account Dimension
    RAISE NOTICE 'Step 2: Merging Account SCD2...';
    SELECT * INTO v_result FROM silver.merge_dim_account_scd2();
    RETURN QUERY SELECT 'SCD2 Accounts'::VARCHAR, 
        (v_result.inserted + v_result.updated)::BIGINT, 'completed'::VARCHAR;
    
    -- Step 3: Transform Transactions
    RAISE NOTICE 'Step 3: Transforming Transactions...';
    SELECT * INTO v_result FROM silver.transform_transactions();
    RETURN QUERY SELECT 'Transform Transactions'::VARCHAR, 
        v_result.loaded::BIGINT, 'completed'::VARCHAR;
    
    -- Step 4: Transform Loans
    RAISE NOTICE 'Step 4: Transforming Loans...';
    SELECT * INTO v_result FROM silver.transform_loans();
    RETURN QUERY SELECT 'Transform Loans'::VARCHAR, 
        v_result.loaded::BIGINT, 'completed'::VARCHAR;
    
    -- Step 5: Deduplication
    RAISE NOTICE 'Step 5: Deduplicating Transactions...';
    SELECT * INTO v_result FROM silver.deduplicate_transactions();
    RETURN QUERY SELECT 'Dedup Transactions'::VARCHAR, 
        v_result.duplicates_removed::BIGINT, 'completed'::VARCHAR;
    
    -- Step 6: Data Quality Scoring
    RAISE NOTICE 'Step 6: Scoring Data Quality...';
    SELECT * INTO v_result FROM silver.score_data_quality_transactions();
    RETURN QUERY SELECT 'DQ Scoring'::VARCHAR, 
        v_result.total_scored::BIGINT, 'completed'::VARCHAR;
    
    RAISE NOTICE 'Silver pipeline complete!';
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION silver.run_silver_pipeline IS 'Master orchestrator — runs full silver ETL: SCD2 merges, transforms, dedup, DQ scoring';

-- ---------------------------------------------------------------------------
-- MONITORING VIEWS
-- ---------------------------------------------------------------------------

CREATE OR REPLACE VIEW silver.v_scd2_change_history AS
SELECT 
    'customer' AS entity_type,
    customer_id AS entity_id,
    customer_code AS entity_code,
    full_name AS entity_name,
    version_number,
    effective_date,
    expiry_date,
    is_current,
    risk_rating AS key_attribute_1,
    segment AS key_attribute_2,
    row_hash,
    created_at AS version_created
FROM silver.dim_customer_scd2
UNION ALL
SELECT 
    'account',
    account_id,
    account_number,
    product_name,
    version_number,
    effective_date,
    expiry_date,
    is_current,
    account_status,
    current_balance::TEXT,
    row_hash,
    created_at
FROM silver.dim_account_scd2
ORDER BY entity_type, entity_id, version_number DESC;

COMMENT ON VIEW silver.v_scd2_change_history IS 'Unified view of all SCD2 dimension changes — shows full history of every entity';

CREATE OR REPLACE VIEW silver.v_data_quality_dashboard AS
SELECT 
    table_name,
    quality_tier,
    COUNT(*) AS record_count,
    ROUND(AVG(completeness_score), 4) AS avg_completeness,
    ROUND(AVG(accuracy_score), 4) AS avg_accuracy,
    ROUND(AVG(consistency_score), 4) AS avg_consistency,
    ROUND(AVG(timeliness_score), 4) AS avg_timeliness,
    ROUND(AVG(overall_score), 4) AS avg_overall,
    ROUND(MIN(overall_score), 4) AS min_score,
    ROUND(MAX(overall_score), 4) AS max_score
FROM silver.data_quality_scores
GROUP BY table_name, quality_tier
ORDER BY table_name, quality_tier;

COMMENT ON VIEW silver.v_data_quality_dashboard IS 'Data quality dashboard — aggregated scores by table and tier';

-- ============================================================================
-- SILVER LAYER STATISTICS
-- ============================================================================
-- Dimension Tables:       2  (SCD Type-2: customers, accounts)
-- Fact Tables:            3  (clean_transactions, clean_loans, clean_wire_transfers)
-- Quality Tables:         1  (data_quality_scores)
-- SCD2 Merge Functions:   2  (customer, account — hash-based change detection)
-- Transform Functions:    2  (transactions, loans — with enrichment)
-- Quality Functions:      2  (deduplication, DQ scoring)
-- Pipeline Orchestrator:  1  (run_silver_pipeline — 6-step master)
-- Monitoring Views:       2  (change_history, quality_dashboard)
-- Generated Columns:     12  (time decomposition, amount bucketing, delinquency)
-- ============================================================================
