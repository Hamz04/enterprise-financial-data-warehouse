-- ============================================================================
-- BRONZE LAYER — RAW DATA INGESTION
-- ============================================================================
-- Purpose: Land raw data from source systems with minimal transformation
-- Pattern: Schema-on-read with validation flags
-- Features: Error logging, data lineage, batch tracking, validation checks
-- ============================================================================

-- ============================================================================
-- BRONZE: ERROR LOG TABLE (Central error capture)
-- ============================================================================

CREATE TABLE bronze.ingestion_errors (
    error_id           BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL,
    source_system      VARCHAR(100) NOT NULL,
    source_table       VARCHAR(100) NOT NULL,
    target_table       VARCHAR(100) NOT NULL,
    record_identifier  VARCHAR(255),
    error_type         VARCHAR(50) NOT NULL CHECK (error_type IN (
        'data_type_mismatch', 'constraint_violation', 'null_violation',
        'duplicate_key', 'referential_integrity', 'business_rule',
        'format_error', 'range_violation', 'unknown'
    )),
    error_severity     VARCHAR(10) NOT NULL CHECK (error_severity IN ('warning', 'error', 'critical')),
    error_message      TEXT NOT NULL,
    raw_record         JSONB,
    field_name         VARCHAR(100),
    field_value        TEXT,
    expected_format    TEXT,
    is_resolved        BOOLEAN NOT NULL DEFAULT FALSE,
    resolved_by        VARCHAR(100),
    resolved_at        TIMESTAMPTZ,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_bronze_errors_batch ON bronze.ingestion_errors(batch_id);
CREATE INDEX idx_bronze_errors_source ON bronze.ingestion_errors(source_system, source_table);
CREATE INDEX idx_bronze_errors_unresolved ON bronze.ingestion_errors(created_at DESC) WHERE is_resolved = FALSE;

COMMENT ON TABLE bronze.ingestion_errors IS 'Central error capture for all bronze layer ingestion — tracks every rejected record';

-- ============================================================================
-- BRONZE: BATCH TRACKING (Data lineage)
-- ============================================================================

CREATE TABLE bronze.batch_tracking (
    batch_id           VARCHAR(50) PRIMARY KEY DEFAULT 'B-' || TO_CHAR(NOW(), 'YYYYMMDD-HH24MISS') || '-' || LPAD(FLOOR(RANDOM() * 10000)::TEXT, 4, '0'),
    source_system      VARCHAR(100) NOT NULL,
    source_file        VARCHAR(500),
    target_table       VARCHAR(100) NOT NULL,
    batch_status       VARCHAR(20) NOT NULL DEFAULT 'started' CHECK (batch_status IN (
        'started', 'validating', 'loading', 'completed', 'failed', 'partial'
    )),
    total_records      BIGINT DEFAULT 0,
    valid_records      BIGINT DEFAULT 0,
    rejected_records   BIGINT DEFAULT 0,
    duplicate_records  BIGINT DEFAULT 0,
    load_strategy      VARCHAR(20) NOT NULL DEFAULT 'append' CHECK (load_strategy IN ('append', 'upsert', 'full_refresh', 'incremental')),
    watermark_column   VARCHAR(100),
    watermark_value    TEXT,
    previous_watermark TEXT,
    checksum           VARCHAR(64),  -- SHA-256 of source data
    start_time         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    end_time           TIMESTAMPTZ,
    duration_seconds   NUMERIC(10,2),
    error_summary      TEXT,
    metadata           JSONB DEFAULT '{}',
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_batch_status ON bronze.batch_tracking(batch_status) WHERE batch_status IN ('started', 'loading', 'validating');
CREATE INDEX idx_batch_source ON bronze.batch_tracking(source_system, target_table);

COMMENT ON TABLE bronze.batch_tracking IS 'Full data lineage — tracks every batch load with watermarks and checksums';

-- ============================================================================
-- BRONZE: RAW CUSTOMERS
-- ============================================================================

CREATE TABLE bronze.raw_customers (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'core_banking',
    source_customer_id VARCHAR(50),
    customer_type      VARCHAR(50),
    first_name         VARCHAR(255),
    last_name          VARCHAR(255),
    business_name      VARCHAR(500),
    tax_id             VARCHAR(50),
    date_of_birth      VARCHAR(20),  -- Raw string, validated later
    email              VARCHAR(500),
    phone_primary      VARCHAR(50),
    phone_secondary    VARCHAR(50),
    address_line1      VARCHAR(500),
    address_line2      VARCHAR(500),
    city               VARCHAR(200),
    state_province     VARCHAR(200),
    postal_code        VARCHAR(50),
    country_code       VARCHAR(10),
    risk_rating        VARCHAR(50),
    kyc_verified       VARCHAR(10),
    segment            VARCHAR(100),
    customer_since     VARCHAR(20),
    raw_payload        JSONB,  -- Original complete record
    
    -- Validation flags
    is_valid           BOOLEAN DEFAULT NULL,  -- NULL = not yet validated
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_raw_customers_batch ON bronze.raw_customers(batch_id);
CREATE INDEX idx_raw_customers_valid ON bronze.raw_customers(is_valid) WHERE is_valid IS NULL;
CREATE INDEX idx_raw_customers_source ON bronze.raw_customers(source_customer_id);

-- ============================================================================
-- BRONZE: RAW ACCOUNTS
-- ============================================================================

CREATE TABLE bronze.raw_accounts (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'core_banking',
    source_account_id  VARCHAR(50),
    account_number     VARCHAR(50),
    source_customer_id VARCHAR(50),
    product_code       VARCHAR(50),
    branch_code        VARCHAR(20),
    account_status     VARCHAR(50),
    opened_date        VARCHAR(20),
    closed_date        VARCHAR(20),
    current_balance    VARCHAR(50),  -- Raw string for decimal validation
    available_balance  VARCHAR(50),
    interest_rate      VARCHAR(20),
    overdraft_limit    VARCHAR(50),
    currency_code      VARCHAR(10),
    raw_payload        JSONB,
    
    is_valid           BOOLEAN DEFAULT NULL,
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_raw_accounts_batch ON bronze.raw_accounts(batch_id);
CREATE INDEX idx_raw_accounts_valid ON bronze.raw_accounts(is_valid) WHERE is_valid IS NULL;

-- ============================================================================
-- BRONZE: RAW TRANSACTIONS
-- ============================================================================

CREATE TABLE bronze.raw_transactions (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'core_banking',
    source_transaction_id VARCHAR(50),
    account_number     VARCHAR(50),
    transaction_type   VARCHAR(50),
    amount             VARCHAR(50),
    currency_code      VARCHAR(10),
    transaction_date   VARCHAR(50),
    posted_date        VARCHAR(20),
    description        VARCHAR(1000),
    category           VARCHAR(200),
    channel            VARCHAR(50),
    merchant_name      VARCHAR(500),
    merchant_category  VARCHAR(200),
    counterparty_account VARCHAR(50),
    branch_code        VARCHAR(20),
    is_recurring       VARCHAR(10),
    ip_address         VARCHAR(50),
    device_fingerprint VARCHAR(500),
    geo_latitude       VARCHAR(30),
    geo_longitude      VARCHAR(30),
    raw_payload        JSONB,
    
    is_valid           BOOLEAN DEFAULT NULL,
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_raw_txn_batch ON bronze.raw_transactions(batch_id);
CREATE INDEX idx_raw_txn_valid ON bronze.raw_transactions(is_valid) WHERE is_valid IS NULL;
CREATE INDEX idx_raw_txn_date ON bronze.raw_transactions(ingested_at DESC);

-- ============================================================================
-- BRONZE: RAW LOANS
-- ============================================================================

CREATE TABLE bronze.raw_loans (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'loan_origination',
    source_loan_id     VARCHAR(50),
    loan_number        VARCHAR(50),
    source_customer_id VARCHAR(50),
    account_number     VARCHAR(50),
    product_code       VARCHAR(50),
    branch_code        VARCHAR(20),
    loan_officer_code  VARCHAR(50),
    loan_status        VARCHAR(50),
    loan_amount        VARCHAR(50),
    disbursed_amount   VARCHAR(50),
    outstanding_balance VARCHAR(50),
    interest_rate      VARCHAR(20),
    rate_type          VARCHAR(50),
    term_months        VARCHAR(10),
    payment_frequency  VARCHAR(50),
    monthly_payment    VARCHAR(50),
    origination_date   VARCHAR(20),
    maturity_date      VARCHAR(20),
    days_past_due      VARCHAR(10),
    collateral_type    VARCHAR(200),
    collateral_value   VARCHAR(50),
    ltv_ratio          VARCHAR(20),
    dti_ratio          VARCHAR(20),
    credit_score       VARCHAR(10),
    risk_grade         VARCHAR(10),
    purpose            VARCHAR(500),
    raw_payload        JSONB,
    
    is_valid           BOOLEAN DEFAULT NULL,
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_raw_loans_batch ON bronze.raw_loans(batch_id);
CREATE INDEX idx_raw_loans_valid ON bronze.raw_loans(is_valid) WHERE is_valid IS NULL;

-- ============================================================================
-- BRONZE: RAW WIRE TRANSFERS
-- ============================================================================

CREATE TABLE bronze.raw_wire_transfers (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'wire_system',
    wire_reference     VARCHAR(100),
    originator_account VARCHAR(50),
    beneficiary_name   VARCHAR(500),
    beneficiary_account VARCHAR(100),
    beneficiary_bank   VARCHAR(500),
    beneficiary_swift  VARCHAR(20),
    beneficiary_country VARCHAR(10),
    amount             VARCHAR(50),
    currency_code      VARCHAR(10),
    purpose            VARCHAR(1000),
    wire_type          VARCHAR(50),
    status             VARCHAR(50),
    initiated_date     VARCHAR(50),
    completed_date     VARCHAR(50),
    fee_amount         VARCHAR(50),
    raw_payload        JSONB,
    
    is_valid           BOOLEAN DEFAULT NULL,
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_raw_wire_batch ON bronze.raw_wire_transfers(batch_id);

-- ============================================================================
-- BRONZE: RAW CREDIT SCORES
-- ============================================================================

CREATE TABLE bronze.raw_credit_scores (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'credit_bureau',
    source_customer_id VARCHAR(50),
    score_date         VARCHAR(20),
    score_value        VARCHAR(10),
    score_provider     VARCHAR(100),
    previous_score     VARCHAR(10),
    factors            TEXT,  -- Raw text, parsed to JSONB in silver
    raw_payload        JSONB,
    
    is_valid           BOOLEAN DEFAULT NULL,
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ============================================================================
-- BRONZE: RAW FRAUD ALERTS (External system feed)
-- ============================================================================

CREATE TABLE bronze.raw_fraud_alerts (
    raw_id             BIGSERIAL PRIMARY KEY,
    batch_id           VARCHAR(50) NOT NULL REFERENCES bronze.batch_tracking(batch_id),
    source_system      VARCHAR(100) NOT NULL DEFAULT 'fraud_detection_engine',
    alert_reference    VARCHAR(100),
    source_customer_id VARCHAR(50),
    account_number     VARCHAR(50),
    transaction_ref    VARCHAR(100),
    alert_type         VARCHAR(100),
    fraud_type         VARCHAR(100),
    severity           VARCHAR(50),
    risk_score         VARCHAR(20),
    detection_method   VARCHAR(100),
    alert_details      TEXT,
    alert_timestamp    VARCHAR(50),
    raw_payload        JSONB,
    
    is_valid           BOOLEAN DEFAULT NULL,
    validation_errors  TEXT[],
    validated_at       TIMESTAMPTZ,
    loaded_to_silver   BOOLEAN NOT NULL DEFAULT FALSE,
    loaded_at          TIMESTAMPTZ,
    
    ingested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ============================================================================
-- BRONZE VALIDATION PROCEDURES
-- ============================================================================

-- ---------------------------------------------------------------------------
-- PROCEDURE: Validate Raw Customers
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bronze.validate_raw_customers(p_batch_id VARCHAR)
RETURNS TABLE(total_records BIGINT, valid_records BIGINT, invalid_records BIGINT) AS $$
DECLARE
    v_errors TEXT[];
    v_record RECORD;
    v_valid_count BIGINT := 0;
    v_invalid_count BIGINT := 0;
    v_total BIGINT := 0;
BEGIN
    FOR v_record IN 
        SELECT * FROM bronze.raw_customers 
        WHERE batch_id = p_batch_id AND is_valid IS NULL
    LOOP
        v_total := v_total + 1;
        v_errors := ARRAY[]::TEXT[];
        
        -- Rule 1: Customer type must be valid
        IF v_record.customer_type NOT IN ('individual', 'business', 'institutional') THEN
            v_errors := array_append(v_errors, 'Invalid customer_type: ' || COALESCE(v_record.customer_type, 'NULL'));
        END IF;
        
        -- Rule 2: Individual must have first + last name
        IF v_record.customer_type = 'individual' AND (v_record.first_name IS NULL OR v_record.last_name IS NULL) THEN
            v_errors := array_append(v_errors, 'Individual customer missing first_name or last_name');
        END IF;
        
        -- Rule 3: Business must have business name
        IF v_record.customer_type IN ('business', 'institutional') AND v_record.business_name IS NULL THEN
            v_errors := array_append(v_errors, 'Business customer missing business_name');
        END IF;
        
        -- Rule 4: Email format validation
        IF v_record.email IS NOT NULL AND v_record.email !~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
            v_errors := array_append(v_errors, 'Invalid email format: ' || v_record.email);
        END IF;
        
        -- Rule 5: Date of birth must be parseable and reasonable
        IF v_record.date_of_birth IS NOT NULL THEN
            BEGIN
                IF v_record.date_of_birth::DATE > CURRENT_DATE - INTERVAL '18 years' THEN
                    v_errors := array_append(v_errors, 'Customer under 18 years old');
                END IF;
                IF v_record.date_of_birth::DATE < '1900-01-01'::DATE THEN
                    v_errors := array_append(v_errors, 'Date of birth before 1900');
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Unparseable date_of_birth: ' || v_record.date_of_birth);
            END;
        END IF;
        
        -- Rule 6: Required address fields
        IF v_record.address_line1 IS NULL OR v_record.city IS NULL OR v_record.state_province IS NULL THEN
            v_errors := array_append(v_errors, 'Missing required address fields');
        END IF;
        
        -- Rule 7: Country code format
        IF v_record.country_code IS NOT NULL AND LENGTH(v_record.country_code) != 2 THEN
            v_errors := array_append(v_errors, 'Invalid country_code length: ' || v_record.country_code);
        END IF;
        
        -- Rule 8: Duplicate source ID check
        IF EXISTS (
            SELECT 1 FROM bronze.raw_customers 
            WHERE source_customer_id = v_record.source_customer_id 
              AND batch_id = p_batch_id 
              AND raw_id < v_record.raw_id
        ) THEN
            v_errors := array_append(v_errors, 'Duplicate source_customer_id in batch');
        END IF;
        
        -- Apply validation result
        IF array_length(v_errors, 1) IS NULL OR array_length(v_errors, 1) = 0 THEN
            UPDATE bronze.raw_customers 
            SET is_valid = TRUE, validation_errors = NULL, validated_at = NOW()
            WHERE raw_id = v_record.raw_id;
            v_valid_count := v_valid_count + 1;
        ELSE
            UPDATE bronze.raw_customers 
            SET is_valid = FALSE, validation_errors = v_errors, validated_at = NOW()
            WHERE raw_id = v_record.raw_id;
            v_invalid_count := v_invalid_count + 1;
            
            -- Log each error
            FOR i IN 1..array_length(v_errors, 1) LOOP
                INSERT INTO bronze.ingestion_errors (
                    batch_id, source_system, source_table, target_table,
                    record_identifier, error_type, error_severity,
                    error_message, raw_record
                ) VALUES (
                    p_batch_id, 'core_banking', 'raw_customers', 'core.customers',
                    v_record.source_customer_id,
                    CASE 
                        WHEN v_errors[i] LIKE 'Invalid%' THEN 'format_error'
                        WHEN v_errors[i] LIKE 'Missing%' THEN 'null_violation'
                        WHEN v_errors[i] LIKE 'Duplicate%' THEN 'duplicate_key'
                        ELSE 'business_rule'
                    END,
                    CASE 
                        WHEN v_errors[i] LIKE 'Duplicate%' THEN 'warning'
                        ELSE 'error'
                    END,
                    v_errors[i],
                    v_record.raw_payload
                );
            END LOOP;
        END IF;
    END LOOP;
    
    -- Update batch tracking
    UPDATE bronze.batch_tracking 
    SET valid_records = v_valid_count,
        rejected_records = v_invalid_count,
        total_records = v_total,
        batch_status = CASE 
            WHEN v_invalid_count = 0 THEN 'completed'
            WHEN v_valid_count = 0 THEN 'failed'
            ELSE 'partial'
        END,
        end_time = NOW(),
        duration_seconds = EXTRACT(EPOCH FROM (NOW() - start_time))
    WHERE batch_id = p_batch_id;
    
    RETURN QUERY SELECT v_total, v_valid_count, v_invalid_count;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION bronze.validate_raw_customers IS 'Validates raw customer records with 8 business rules and logs all errors';

-- ---------------------------------------------------------------------------
-- PROCEDURE: Validate Raw Transactions
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bronze.validate_raw_transactions(p_batch_id VARCHAR)
RETURNS TABLE(total_records BIGINT, valid_records BIGINT, invalid_records BIGINT) AS $$
DECLARE
    v_errors TEXT[];
    v_record RECORD;
    v_valid_count BIGINT := 0;
    v_invalid_count BIGINT := 0;
    v_total BIGINT := 0;
    v_amount NUMERIC;
BEGIN
    FOR v_record IN 
        SELECT * FROM bronze.raw_transactions 
        WHERE batch_id = p_batch_id AND is_valid IS NULL
    LOOP
        v_total := v_total + 1;
        v_errors := ARRAY[]::TEXT[];
        
        -- Rule 1: Account number required
        IF v_record.account_number IS NULL OR TRIM(v_record.account_number) = '' THEN
            v_errors := array_append(v_errors, 'Missing account_number');
        END IF;
        
        -- Rule 2: Valid transaction type
        IF v_record.transaction_type NOT IN ('deposit', 'withdrawal', 'transfer', 'payment', 'refund', 'fee', 'interest', 'dividend') THEN
            v_errors := array_append(v_errors, 'Invalid transaction_type: ' || COALESCE(v_record.transaction_type, 'NULL'));
        END IF;
        
        -- Rule 3: Amount must be a positive number
        BEGIN
            v_amount := v_record.amount::NUMERIC;
            IF v_amount <= 0 THEN
                v_errors := array_append(v_errors, 'Amount must be positive: ' || v_record.amount);
            END IF;
            IF v_amount > 999999999.99 THEN
                v_errors := array_append(v_errors, 'Amount exceeds maximum: ' || v_record.amount);
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_errors := array_append(v_errors, 'Non-numeric amount: ' || COALESCE(v_record.amount, 'NULL'));
        END;
        
        -- Rule 4: Transaction date must be parseable
        IF v_record.transaction_date IS NOT NULL THEN
            BEGIN
                PERFORM v_record.transaction_date::TIMESTAMPTZ;
                IF v_record.transaction_date::TIMESTAMPTZ > NOW() + INTERVAL '1 day' THEN
                    v_errors := array_append(v_errors, 'Future transaction date: ' || v_record.transaction_date);
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Unparseable transaction_date: ' || v_record.transaction_date);
            END;
        ELSE
            v_errors := array_append(v_errors, 'Missing transaction_date');
        END IF;
        
        -- Rule 5: Valid channel
        IF v_record.channel IS NOT NULL AND v_record.channel NOT IN ('branch', 'atm', 'online', 'mobile', 'phone', 'wire', 'ach', 'pos') THEN
            v_errors := array_append(v_errors, 'Invalid channel: ' || v_record.channel);
        END IF;
        
        -- Rule 6: Currency code format
        IF v_record.currency_code IS NOT NULL AND LENGTH(v_record.currency_code) != 3 THEN
            v_errors := array_append(v_errors, 'Invalid currency_code: ' || v_record.currency_code);
        END IF;
        
        -- Rule 7: Geo coordinates sanity check
        IF v_record.geo_latitude IS NOT NULL THEN
            BEGIN
                IF v_record.geo_latitude::NUMERIC < -90 OR v_record.geo_latitude::NUMERIC > 90 THEN
                    v_errors := array_append(v_errors, 'Latitude out of range: ' || v_record.geo_latitude);
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Invalid latitude format');
            END;
        END IF;
        
        IF v_record.geo_longitude IS NOT NULL THEN
            BEGIN
                IF v_record.geo_longitude::NUMERIC < -180 OR v_record.geo_longitude::NUMERIC > 180 THEN
                    v_errors := array_append(v_errors, 'Longitude out of range: ' || v_record.geo_longitude);
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Invalid longitude format');
            END;
        END IF;
        
        -- Rule 8: IP address format
        IF v_record.ip_address IS NOT NULL THEN
            BEGIN
                PERFORM v_record.ip_address::INET;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Invalid IP address format: ' || v_record.ip_address);
            END;
        END IF;
        
        -- Apply result
        IF array_length(v_errors, 1) IS NULL OR array_length(v_errors, 1) = 0 THEN
            UPDATE bronze.raw_transactions 
            SET is_valid = TRUE, validation_errors = NULL, validated_at = NOW()
            WHERE raw_id = v_record.raw_id;
            v_valid_count := v_valid_count + 1;
        ELSE
            UPDATE bronze.raw_transactions 
            SET is_valid = FALSE, validation_errors = v_errors, validated_at = NOW()
            WHERE raw_id = v_record.raw_id;
            v_invalid_count := v_invalid_count + 1;
            
            FOR i IN 1..array_length(v_errors, 1) LOOP
                INSERT INTO bronze.ingestion_errors (
                    batch_id, source_system, source_table, target_table,
                    record_identifier, error_type, error_severity,
                    error_message, raw_record
                ) VALUES (
                    p_batch_id, 'core_banking', 'raw_transactions', 'core.transactions',
                    v_record.source_transaction_id,
                    CASE 
                        WHEN v_errors[i] LIKE 'Non-numeric%' OR v_errors[i] LIKE 'Unparseable%' THEN 'data_type_mismatch'
                        WHEN v_errors[i] LIKE 'Missing%' THEN 'null_violation'
                        WHEN v_errors[i] LIKE '%out of range%' OR v_errors[i] LIKE '%exceeds%' THEN 'range_violation'
                        WHEN v_errors[i] LIKE 'Invalid%' THEN 'format_error'
                        ELSE 'business_rule'
                    END,
                    'error',
                    v_errors[i],
                    v_record.raw_payload
                );
            END LOOP;
        END IF;
    END LOOP;
    
    UPDATE bronze.batch_tracking 
    SET valid_records = v_valid_count,
        rejected_records = v_invalid_count,
        total_records = v_total,
        batch_status = CASE 
            WHEN v_invalid_count = 0 THEN 'completed'
            WHEN v_valid_count = 0 THEN 'failed'
            ELSE 'partial'
        END,
        end_time = NOW(),
        duration_seconds = EXTRACT(EPOCH FROM (NOW() - start_time))
    WHERE batch_id = p_batch_id;
    
    RETURN QUERY SELECT v_total, v_valid_count, v_invalid_count;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION bronze.validate_raw_transactions IS 'Validates raw transactions with 8 rules: types, amounts, dates, geo, IP';

-- ---------------------------------------------------------------------------
-- PROCEDURE: Validate Raw Loans
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bronze.validate_raw_loans(p_batch_id VARCHAR)
RETURNS TABLE(total_records BIGINT, valid_records BIGINT, invalid_records BIGINT) AS $$
DECLARE
    v_errors TEXT[];
    v_record RECORD;
    v_valid_count BIGINT := 0;
    v_invalid_count BIGINT := 0;
    v_total BIGINT := 0;
BEGIN
    FOR v_record IN 
        SELECT * FROM bronze.raw_loans 
        WHERE batch_id = p_batch_id AND is_valid IS NULL
    LOOP
        v_total := v_total + 1;
        v_errors := ARRAY[]::TEXT[];
        
        -- Rule 1: Required fields
        IF v_record.loan_number IS NULL THEN
            v_errors := array_append(v_errors, 'Missing loan_number');
        END IF;
        IF v_record.source_customer_id IS NULL THEN
            v_errors := array_append(v_errors, 'Missing source_customer_id');
        END IF;
        
        -- Rule 2: Loan amount must be positive
        BEGIN
            IF v_record.loan_amount::NUMERIC <= 0 THEN
                v_errors := array_append(v_errors, 'Loan amount must be positive');
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_errors := array_append(v_errors, 'Non-numeric loan_amount: ' || COALESCE(v_record.loan_amount, 'NULL'));
        END;
        
        -- Rule 3: Interest rate bounds (0-100%)
        BEGIN
            IF v_record.interest_rate::NUMERIC < 0 OR v_record.interest_rate::NUMERIC > 1 THEN
                v_errors := array_append(v_errors, 'Interest rate out of range: ' || v_record.interest_rate);
            END IF;
        EXCEPTION WHEN OTHERS THEN
            IF v_record.interest_rate IS NOT NULL THEN
                v_errors := array_append(v_errors, 'Non-numeric interest_rate: ' || v_record.interest_rate);
            END IF;
        END;
        
        -- Rule 4: Term months must be positive integer
        BEGIN
            IF v_record.term_months::INTEGER <= 0 THEN
                v_errors := array_append(v_errors, 'Term months must be positive');
            END IF;
            IF v_record.term_months::INTEGER > 480 THEN -- 40 years max
                v_errors := array_append(v_errors, 'Term months exceeds 480 (40 years)');
            END IF;
        EXCEPTION WHEN OTHERS THEN
            IF v_record.term_months IS NOT NULL THEN
                v_errors := array_append(v_errors, 'Non-integer term_months: ' || v_record.term_months);
            END IF;
        END;
        
        -- Rule 5: Maturity date must be after origination
        IF v_record.origination_date IS NOT NULL AND v_record.maturity_date IS NOT NULL THEN
            BEGIN
                IF v_record.maturity_date::DATE <= v_record.origination_date::DATE THEN
                    v_errors := array_append(v_errors, 'Maturity date must be after origination date');
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Unparseable loan dates');
            END;
        END IF;
        
        -- Rule 6: Risk grade validation
        IF v_record.risk_grade IS NOT NULL AND v_record.risk_grade NOT IN ('AA', 'A', 'BB', 'B', 'CC', 'C', 'D', 'F') THEN
            v_errors := array_append(v_errors, 'Invalid risk_grade: ' || v_record.risk_grade);
        END IF;
        
        -- Rule 7: LTV ratio sanity check
        IF v_record.ltv_ratio IS NOT NULL THEN
            BEGIN
                IF v_record.ltv_ratio::NUMERIC > 2.0 OR v_record.ltv_ratio::NUMERIC < 0 THEN
                    v_errors := array_append(v_errors, 'LTV ratio out of range: ' || v_record.ltv_ratio);
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Non-numeric ltv_ratio');
            END;
        END IF;
        
        -- Rule 8: Credit score range
        IF v_record.credit_score IS NOT NULL THEN
            BEGIN
                IF v_record.credit_score::INTEGER < 300 OR v_record.credit_score::INTEGER > 850 THEN
                    v_errors := array_append(v_errors, 'Credit score out of range: ' || v_record.credit_score);
                END IF;
            EXCEPTION WHEN OTHERS THEN
                v_errors := array_append(v_errors, 'Non-integer credit_score');
            END;
        END IF;
        
        -- Apply result
        IF array_length(v_errors, 1) IS NULL OR array_length(v_errors, 1) = 0 THEN
            UPDATE bronze.raw_loans 
            SET is_valid = TRUE, validation_errors = NULL, validated_at = NOW()
            WHERE raw_id = v_record.raw_id;
            v_valid_count := v_valid_count + 1;
        ELSE
            UPDATE bronze.raw_loans 
            SET is_valid = FALSE, validation_errors = v_errors, validated_at = NOW()
            WHERE raw_id = v_record.raw_id;
            v_invalid_count := v_invalid_count + 1;
            
            FOR i IN 1..array_length(v_errors, 1) LOOP
                INSERT INTO bronze.ingestion_errors (
                    batch_id, source_system, source_table, target_table,
                    record_identifier, error_type, error_severity,
                    error_message, raw_record
                ) VALUES (
                    p_batch_id, 'loan_origination', 'raw_loans', 'core.loans',
                    v_record.loan_number,
                    CASE 
                        WHEN v_errors[i] LIKE 'Non-%' THEN 'data_type_mismatch'
                        WHEN v_errors[i] LIKE 'Missing%' THEN 'null_violation'
                        WHEN v_errors[i] LIKE '%out of range%' OR v_errors[i] LIKE '%exceeds%' THEN 'range_violation'
                        ELSE 'business_rule'
                    END,
                    'error',
                    v_errors[i],
                    v_record.raw_payload
                );
            END LOOP;
        END IF;
    END LOOP;
    
    UPDATE bronze.batch_tracking 
    SET valid_records = v_valid_count,
        rejected_records = v_invalid_count,
        total_records = v_total,
        batch_status = CASE 
            WHEN v_invalid_count = 0 THEN 'completed'
            WHEN v_valid_count = 0 THEN 'failed'
            ELSE 'partial'
        END,
        end_time = NOW(),
        duration_seconds = EXTRACT(EPOCH FROM (NOW() - start_time))
    WHERE batch_id = p_batch_id;
    
    RETURN QUERY SELECT v_total, v_valid_count, v_invalid_count;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION bronze.validate_raw_loans IS 'Validates raw loans with 8 rules covering amounts, dates, risk grades, and credit scores';

-- ---------------------------------------------------------------------------
-- MASTER INGESTION PROCEDURE: Orchestrates a full batch load
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION bronze.ingest_batch(
    p_source_system VARCHAR,
    p_source_file VARCHAR DEFAULT NULL,
    p_target_table VARCHAR DEFAULT NULL,
    p_load_strategy VARCHAR DEFAULT 'append'
)
RETURNS VARCHAR AS $$
DECLARE
    v_batch_id VARCHAR;
BEGIN
    -- Create batch tracking record
    INSERT INTO bronze.batch_tracking (
        source_system, source_file, target_table, 
        load_strategy, batch_status
    ) VALUES (
        p_source_system, p_source_file, COALESCE(p_target_table, 'multiple'),
        p_load_strategy, 'started'
    ) RETURNING batch_id INTO v_batch_id;
    
    -- Update status to validating
    UPDATE bronze.batch_tracking 
    SET batch_status = 'validating' 
    WHERE batch_id = v_batch_id;
    
    -- Log start in ETL jobs
    INSERT INTO core.etl_jobs (
        job_name, job_type, source_system, target_schema, target_table,
        status, start_time
    ) VALUES (
        'Bronze Ingestion: ' || p_source_system,
        'bronze_load',
        p_source_system,
        'bronze',
        COALESCE(p_target_table, 'multiple'),
        'running',
        NOW()
    );
    
    RETURN v_batch_id;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION bronze.ingest_batch IS 'Master ingestion orchestrator — creates batch tracking and initiates ETL pipeline';

-- ---------------------------------------------------------------------------
-- DATA QUALITY DASHBOARD VIEW
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW bronze.v_data_quality_summary AS
SELECT 
    bt.batch_id,
    bt.source_system,
    bt.target_table,
    bt.batch_status,
    bt.total_records,
    bt.valid_records,
    bt.rejected_records,
    bt.duplicate_records,
    CASE WHEN bt.total_records > 0 
         THEN ROUND((bt.valid_records::NUMERIC / bt.total_records) * 100, 2)
         ELSE 0 
    END AS acceptance_rate_pct,
    CASE WHEN bt.total_records > 0 
         THEN ROUND((bt.rejected_records::NUMERIC / bt.total_records) * 100, 2)
         ELSE 0 
    END AS rejection_rate_pct,
    bt.load_strategy,
    bt.duration_seconds,
    bt.start_time,
    bt.end_time,
    (
        SELECT COUNT(*) 
        FROM bronze.ingestion_errors ie 
        WHERE ie.batch_id = bt.batch_id AND ie.error_severity = 'critical'
    ) AS critical_errors,
    (
        SELECT json_agg(DISTINCT ie.error_type)
        FROM bronze.ingestion_errors ie 
        WHERE ie.batch_id = bt.batch_id
    ) AS error_types_found
FROM bronze.batch_tracking bt
ORDER BY bt.start_time DESC;

COMMENT ON VIEW bronze.v_data_quality_summary IS 'Real-time data quality dashboard showing acceptance/rejection rates per batch';

-- ---------------------------------------------------------------------------
-- ERROR ANALYSIS VIEW
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW bronze.v_error_analysis AS
SELECT 
    source_system,
    source_table,
    error_type,
    error_severity,
    COUNT(*) AS error_count,
    COUNT(DISTINCT batch_id) AS batches_affected,
    MIN(created_at) AS first_occurrence,
    MAX(created_at) AS last_occurrence,
    COUNT(*) FILTER (WHERE is_resolved = FALSE) AS unresolved_count,
    ROUND(
        COUNT(*) FILTER (WHERE is_resolved = TRUE)::NUMERIC / 
        NULLIF(COUNT(*), 0) * 100, 2
    ) AS resolution_rate_pct
FROM bronze.ingestion_errors
GROUP BY source_system, source_table, error_type, error_severity
ORDER BY error_count DESC;

COMMENT ON VIEW bronze.v_error_analysis IS 'Aggregated error analysis — identifies systemic data quality issues across batches';

-- ============================================================================
-- BRONZE LAYER STATISTICS
-- ============================================================================
-- Staging Tables:          7  (customers, accounts, transactions, loans, wires, credit scores, fraud alerts)
-- Infrastructure Tables:   2  (batch_tracking, ingestion_errors)
-- Validation Functions:    3  (customers, transactions, loans)
-- Orchestration Functions:  1  (ingest_batch)
-- Monitoring Views:        2  (data_quality_summary, error_analysis)
-- Validation Rules:       24  (8 per entity)
-- ============================================================================
