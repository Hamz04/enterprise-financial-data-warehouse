-- ============================================================================
-- STORED PROCEDURES & FUNCTIONS
-- ============================================================================
-- Production-grade PL/pgSQL: ETL orchestration, dynamic reporting,
-- error handling with TRY-CATCH, parameterized business logic, table functions
-- Target: PostgreSQL 15+
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS reporting;
CREATE SCHEMA IF NOT EXISTS etl;
CREATE SEQUENCE IF NOT EXISTS core.account_number_seq START WITH 10000001;

-- **************************************************************************
-- SECTION 1: UTILITY FUNCTIONS
-- **************************************************************************

-- Function: Generate a unique account number with checksum
CREATE OR REPLACE FUNCTION core.generate_account_number(
    p_branch_id   INT,
    p_account_type TEXT
) RETURNS TEXT
LANGUAGE plpgsql
AS $$
DECLARE
    v_prefix     TEXT;
    v_sequence   BIGINT;
    v_base       TEXT;
    v_checksum   INT;
BEGIN
    v_prefix := CASE p_account_type
        WHEN 'checking'    THEN 'CHK'
        WHEN 'savings'     THEN 'SAV'
        WHEN 'money_market' THEN 'MMK'
        WHEN 'cd'          THEN 'CRT'
        WHEN 'ira'         THEN 'IRA'
        ELSE 'GEN'
    END;

    v_sequence := nextval('core.account_number_seq');
    v_base := v_prefix || LPAD(p_branch_id::TEXT, 3, '0') || LPAD(v_sequence::TEXT, 8, '0');

    -- Luhn-style checksum
    v_checksum := 0;
    FOR i IN 1..LENGTH(v_base) LOOP
        v_checksum := v_checksum + ASCII(SUBSTR(v_base, i, 1)) * i;
    END LOOP;
    v_checksum := v_checksum % 97;

    RETURN v_base || '-' || LPAD(v_checksum::TEXT, 2, '0');
END;
$$;


-- Function: Calculate compound interest schedule
CREATE OR REPLACE FUNCTION core.calculate_compound_interest(
    p_principal     NUMERIC,
    p_annual_rate   NUMERIC,
    p_periods       INT,
    p_compound_freq INT DEFAULT 12
) RETURNS TABLE (
    period          INT,
    opening_balance NUMERIC,
    interest_earned NUMERIC,
    closing_balance NUMERIC
)
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_rate    NUMERIC;
    v_balance NUMERIC;
    v_interest NUMERIC;
BEGIN
    v_rate := p_annual_rate / 100.0 / p_compound_freq;
    v_balance := p_principal;

    FOR i IN 1..p_periods LOOP
        v_interest := ROUND(v_balance * v_rate, 2);
        period          := i;
        opening_balance := v_balance;
        interest_earned := v_interest;
        closing_balance := v_balance + v_interest;
        v_balance := closing_balance;
        RETURN NEXT;
    END LOOP;
END;
$$;

COMMENT ON FUNCTION core.calculate_compound_interest IS
    'Returns period-by-period compound interest schedule. Usage: SELECT * FROM core.calculate_compound_interest(10000, 5.25, 36);';


-- Function: Mask sensitive data (PII)
CREATE OR REPLACE FUNCTION core.mask_pii(
    p_value TEXT,
    p_type  TEXT DEFAULT 'generic'
) RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE
AS $$
BEGIN
    IF p_value IS NULL THEN RETURN NULL; END IF;
    RETURN CASE p_type
        WHEN 'email'   THEN LEFT(p_value, 2) || '****' || SUBSTRING(p_value FROM POSITION('@' IN p_value))
        WHEN 'phone'   THEN '***-***-' || RIGHT(p_value, 4)
        WHEN 'ssn'     THEN '***-**-' || RIGHT(p_value, 4)
        WHEN 'account' THEN REPEAT('*', LENGTH(p_value) - 4) || RIGHT(p_value, 4)
        ELSE LEFT(p_value, 1) || REPEAT('*', GREATEST(LENGTH(p_value) - 2, 0)) || RIGHT(p_value, 1)
    END;
END;
$$;


-- **************************************************************************
-- SECTION 2: TRANSACTION PROCESSING — ACID-COMPLIANT FUNDS TRANSFER
-- **************************************************************************

CREATE OR REPLACE PROCEDURE core.transfer_funds(
    p_source_account_id  INT,
    p_dest_account_id    INT,
    p_amount             NUMERIC,
    p_description        TEXT DEFAULT NULL,
    p_initiated_by       INT DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_source_balance NUMERIC;
    v_source_status  TEXT;
    v_dest_status    TEXT;
    v_txn_out_id     INT;
    v_txn_in_id      INT;
    v_batch_ref      UUID;
BEGIN
    v_batch_ref := gen_random_uuid();

    -- Validate
    IF p_amount <= 0 THEN
        RAISE EXCEPTION 'Transfer amount must be positive. Got: %', p_amount
            USING ERRCODE = 'check_violation';
    END IF;
    IF p_source_account_id = p_dest_account_id THEN
        RAISE EXCEPTION 'Cannot transfer to the same account'
            USING ERRCODE = 'check_violation';
    END IF;

    -- Lock both accounts ordered by ID to prevent deadlocks
    IF p_source_account_id < p_dest_account_id THEN
        SELECT current_balance, account_status INTO v_source_balance, v_source_status
        FROM core.accounts WHERE account_id = p_source_account_id FOR UPDATE;
        SELECT account_status INTO v_dest_status
        FROM core.accounts WHERE account_id = p_dest_account_id FOR UPDATE;
    ELSE
        SELECT account_status INTO v_dest_status
        FROM core.accounts WHERE account_id = p_dest_account_id FOR UPDATE;
        SELECT current_balance, account_status INTO v_source_balance, v_source_status
        FROM core.accounts WHERE account_id = p_source_account_id FOR UPDATE;
    END IF;

    -- Existence and status checks
    IF v_source_status IS NULL THEN
        RAISE EXCEPTION 'Source account % not found', p_source_account_id;
    END IF;
    IF v_dest_status IS NULL THEN
        RAISE EXCEPTION 'Destination account % not found', p_dest_account_id;
    END IF;
    IF v_source_status != 'active' THEN
        RAISE EXCEPTION 'Source account is % — transfers not allowed', v_source_status;
    END IF;
    IF v_dest_status NOT IN ('active', 'dormant') THEN
        RAISE EXCEPTION 'Destination account is % — cannot receive funds', v_dest_status;
    END IF;
    IF v_source_balance < p_amount THEN
        RAISE EXCEPTION 'Insufficient funds. Balance: %, Requested: %',
            v_source_balance, p_amount USING ERRCODE = 'check_violation';
    END IF;

    -- Execute transfer
    UPDATE core.accounts SET current_balance = current_balance - p_amount, updated_at = NOW()
    WHERE account_id = p_source_account_id;

    UPDATE core.accounts SET current_balance = current_balance + p_amount, updated_at = NOW()
    WHERE account_id = p_dest_account_id;

    INSERT INTO core.transactions (account_id, transaction_type, amount, description, source_account_id, transaction_date, status)
    VALUES (p_source_account_id, 'transfer_out', p_amount,
            COALESCE(p_description, 'Transfer to account ' || p_dest_account_id),
            p_dest_account_id, NOW(), 'completed')
    RETURNING transaction_id INTO v_txn_out_id;

    INSERT INTO core.transactions (account_id, transaction_type, amount, description, source_account_id, transaction_date, status)
    VALUES (p_dest_account_id, 'transfer_in', p_amount,
            COALESCE(p_description, 'Transfer from account ' || p_source_account_id),
            p_source_account_id, NOW(), 'completed')
    RETURNING transaction_id INTO v_txn_in_id;

    -- Audit log
    INSERT INTO core.audit_log (table_name, record_id, action, old_values, new_values, performed_by)
    VALUES ('transfers', v_txn_out_id, 'TRANSFER',
        jsonb_build_object('source_balance_before', v_source_balance),
        jsonb_build_object('source_account', p_source_account_id, 'dest_account', p_dest_account_id,
            'amount', p_amount, 'out_txn_id', v_txn_out_id, 'in_txn_id', v_txn_in_id, 'batch_ref', v_batch_ref),
        p_initiated_by);

    RAISE NOTICE 'Transfer complete: $% from account % to account % (ref: %)',
        p_amount, p_source_account_id, p_dest_account_id, v_batch_ref;

EXCEPTION WHEN OTHERS THEN
    INSERT INTO core.audit_log (table_name, record_id, action, old_values, new_values, performed_by)
    VALUES ('transfers', -1, 'TRANSFER_FAILED',
        jsonb_build_object('source_account', p_source_account_id, 'dest_account', p_dest_account_id, 'amount', p_amount),
        jsonb_build_object('error_code', SQLSTATE, 'error_message', SQLERRM),
        p_initiated_by);
    RAISE;
END;
$$;

COMMENT ON PROCEDURE core.transfer_funds IS
    'ACID-compliant funds transfer with deadlock prevention, validation, and audit logging.';


-- **************************************************************************
-- SECTION 3: ETL PIPELINE ORCHESTRATOR
-- **************************************************************************

CREATE OR REPLACE PROCEDURE etl.run_full_pipeline(
    p_batch_date   DATE DEFAULT CURRENT_DATE,
    p_force_reload BOOLEAN DEFAULT FALSE
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_batch_id      BIGINT;
    v_step          TEXT;
    v_start_time    TIMESTAMPTZ;
    v_rows_affected BIGINT;
    v_error_count   INT := 0;
    v_total_rows    BIGINT := 0;
BEGIN
    v_start_time := clock_timestamp();

    INSERT INTO bronze.batch_tracking (source_system, batch_start_time, status, records_expected)
    VALUES ('full_pipeline', v_start_time, 'running', 0)
    RETURNING batch_id INTO v_batch_id;

    RAISE NOTICE '[%] Pipeline started — batch_id: %, date: %', clock_timestamp(), v_batch_id, p_batch_date;

    -- =================================================================
    -- STEP 1: Bronze Layer — Raw Data Ingestion
    -- =================================================================
    BEGIN
        v_step := 'bronze_customers';
        RAISE NOTICE '[%] Step 1a: Loading bronze customers...', clock_timestamp();

        INSERT INTO bronze.stg_customers (
            source_customer_id, raw_first_name, raw_last_name,
            raw_email, raw_phone, raw_address, raw_city, raw_state, raw_zip,
            source_system, batch_id
        )
        SELECT c.customer_id::TEXT, c.first_name, c.last_name, c.email, c.phone,
               c.address_line1, c.city, c.state, c.zip_code, 'core_oltp', v_batch_id
        FROM core.customers c
        WHERE c.updated_at >= p_batch_date - INTERVAL '1 day' OR p_force_reload;

        GET DIAGNOSTICS v_rows_affected = ROW_COUNT;
        v_total_rows := v_total_rows + v_rows_affected;
        RAISE NOTICE '[%] — Loaded % customer records', clock_timestamp(), v_rows_affected;
    EXCEPTION WHEN OTHERS THEN
        v_error_count := v_error_count + 1;
        INSERT INTO bronze.ingestion_errors (batch_id, source_system, error_code, error_message, source_table, error_timestamp)
        VALUES (v_batch_id, 'core_oltp', SQLSTATE, SQLERRM, 'customers', NOW());
        RAISE WARNING 'Bronze customers failed: %', SQLERRM;
    END;

    BEGIN
        v_step := 'bronze_transactions';
        RAISE NOTICE '[%] Step 1b: Loading bronze transactions...', clock_timestamp();

        INSERT INTO bronze.stg_transactions (
            source_transaction_id, source_account_id, raw_type,
            raw_amount, raw_date, raw_description, source_system, batch_id
        )
        SELECT t.transaction_id::TEXT, t.account_id::TEXT, t.transaction_type::TEXT,
               t.amount, t.transaction_date, t.description, 'core_oltp', v_batch_id
        FROM core.transactions t
        WHERE t.transaction_date >= p_batch_date - INTERVAL '1 day' OR p_force_reload;

        GET DIAGNOSTICS v_rows_affected = ROW_COUNT;
        v_total_rows := v_total_rows + v_rows_affected;
        RAISE NOTICE '[%] — Loaded % transaction records', clock_timestamp(), v_rows_affected;
    EXCEPTION WHEN OTHERS THEN
        v_error_count := v_error_count + 1;
        INSERT INTO bronze.ingestion_errors (batch_id, source_system, error_code, error_message, source_table, error_timestamp)
        VALUES (v_batch_id, 'core_oltp', SQLSTATE, SQLERRM, 'transactions', NOW());
        RAISE WARNING 'Bronze transactions failed: %', SQLERRM;
    END;

    -- =================================================================
    -- STEP 2: Silver Layer — Cleanse and Transform (SCD Type-2)
    -- =================================================================
    BEGIN
        v_step := 'silver_customers';
        RAISE NOTICE '[%] Step 2: Running silver transforms...', clock_timestamp();

        -- Close changed records
        UPDATE silver.dim_customer_scd2 scd
        SET effective_end_date = p_batch_date, is_current = FALSE, updated_at = NOW()
        FROM bronze.stg_customers stg
        WHERE scd.source_customer_id = stg.source_customer_id
          AND scd.is_current = TRUE AND stg.batch_id = v_batch_id
          AND (scd.email != LOWER(TRIM(stg.raw_email))
               OR scd.phone != REGEXP_REPLACE(stg.raw_phone, '[^0-9]', '', 'g')
               OR scd.city != INITCAP(TRIM(stg.raw_city))
               OR scd.state != UPPER(TRIM(stg.raw_state)));

        GET DIAGNOSTICS v_rows_affected = ROW_COUNT;
        RAISE NOTICE '[%] — Closed % changed SCD2 records', clock_timestamp(), v_rows_affected;

        -- Insert new/changed records with data quality scoring
        INSERT INTO silver.dim_customer_scd2 (
            source_customer_id, first_name, last_name, email, phone,
            address, city, state, zip_code,
            effective_start_date, effective_end_date, is_current, data_quality_score
        )
        SELECT
            stg.source_customer_id,
            INITCAP(TRIM(stg.raw_first_name)), INITCAP(TRIM(stg.raw_last_name)),
            LOWER(TRIM(stg.raw_email)),
            REGEXP_REPLACE(stg.raw_phone, '[^0-9]', '', 'g'),
            TRIM(stg.raw_address), INITCAP(TRIM(stg.raw_city)),
            UPPER(TRIM(stg.raw_state)), TRIM(stg.raw_zip),
            p_batch_date, '9999-12-31'::DATE, TRUE,
            (CASE WHEN stg.raw_email ~ '^[A-Za-z0-9._%+-]+@' THEN 25 ELSE 0 END +
             CASE WHEN LENGTH(REGEXP_REPLACE(stg.raw_phone, '[^0-9]', '', 'g')) >= 10 THEN 25 ELSE 0 END +
             CASE WHEN LENGTH(TRIM(stg.raw_first_name)) > 0 THEN 25 ELSE 0 END +
             CASE WHEN LENGTH(TRIM(stg.raw_zip)) >= 5 THEN 25 ELSE 0 END)
        FROM bronze.stg_customers stg
        WHERE stg.batch_id = v_batch_id
          AND NOT EXISTS (
              SELECT 1 FROM silver.dim_customer_scd2 scd
              WHERE scd.source_customer_id = stg.source_customer_id AND scd.is_current = TRUE
          );

        GET DIAGNOSTICS v_rows_affected = ROW_COUNT;
        v_total_rows := v_total_rows + v_rows_affected;
        RAISE NOTICE '[%] — Inserted % new SCD2 records', clock_timestamp(), v_rows_affected;
    EXCEPTION WHEN OTHERS THEN
        v_error_count := v_error_count + 1;
        RAISE WARNING 'Silver transforms failed: %', SQLERRM;
    END;

    -- =================================================================
    -- STEP 3: Gold Layer — Refresh Materialized Views
    -- =================================================================
    BEGIN
        v_step := 'gold_refresh';
        RAISE NOTICE '[%] Step 3: Refreshing gold layer views...', clock_timestamp();

        REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_customer_360;
        REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_branch_performance;
        REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_daily_transaction_summary;
        REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_loan_portfolio_risk;
        REFRESH MATERIALIZED VIEW CONCURRENTLY gold.mv_fraud_alerts;

        RAISE NOTICE '[%] — All gold views refreshed', clock_timestamp();
    EXCEPTION WHEN OTHERS THEN
        v_error_count := v_error_count + 1;
        RAISE WARNING 'Gold refresh failed: % (step: %)', SQLERRM, v_step;
    END;

    -- =================================================================
    -- STEP 4: Finalize Batch
    -- =================================================================
    UPDATE bronze.batch_tracking
    SET batch_end_time = clock_timestamp(),
        status = CASE WHEN v_error_count = 0 THEN 'completed' ELSE 'completed_with_errors' END,
        records_processed = v_total_rows, records_failed = v_error_count
    WHERE batch_id = v_batch_id;

    RAISE NOTICE '[%] Pipeline complete — batch: %, rows: %, errors: %, duration: %',
        clock_timestamp(), v_batch_id, v_total_rows, v_error_count, clock_timestamp() - v_start_time;
END;
$$;

COMMENT ON PROCEDURE etl.run_full_pipeline IS
    'Orchestrates full Bronze > Silver > Gold ETL pipeline with error isolation per step.';


-- **************************************************************************
-- SECTION 4: DYNAMIC REPORTING
-- **************************************************************************

-- Function: Dynamic account statement generator
CREATE OR REPLACE FUNCTION core.generate_account_statement(
    p_account_id   INT,
    p_start_date   DATE DEFAULT (CURRENT_DATE - INTERVAL '30 days')::DATE,
    p_end_date     DATE DEFAULT CURRENT_DATE,
    p_include_fees BOOLEAN DEFAULT TRUE
) RETURNS TABLE (
    line_num        INT,
    txn_date        DATE,
    description     TEXT,
    debit           NUMERIC,
    credit          NUMERIC,
    running_balance NUMERIC,
    txn_type        TEXT,
    reference_id    INT
)
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_opening_balance NUMERIC;
BEGIN
    IF NOT EXISTS(SELECT 1 FROM core.accounts WHERE account_id = p_account_id) THEN
        RAISE EXCEPTION 'Account % not found', p_account_id;
    END IF;

    SELECT COALESCE(SUM(
        CASE WHEN t.transaction_type IN ('deposit','transfer_in','interest_credit','refund') THEN t.amount ELSE -t.amount END
    ), 0) INTO v_opening_balance
    FROM core.transactions t
    WHERE t.account_id = p_account_id AND t.transaction_date < p_start_date;

    RETURN QUERY
    WITH opening AS (
        SELECT 0 AS ln, p_start_date AS td, 'Opening Balance'::TEXT AS descr,
               NULL::NUMERIC AS db, NULL::NUMERIC AS cr, v_opening_balance AS rb,
               'opening'::TEXT AS tt, NULL::INT AS rid
    ),
    txns AS (
        SELECT
            ROW_NUMBER() OVER (ORDER BY t.transaction_date, t.transaction_id)::INT,
            t.transaction_date::DATE,
            COALESCE(t.description, t.transaction_type::TEXT),
            CASE WHEN t.transaction_type IN ('withdrawal','transfer_out','fee','loan_payment') THEN t.amount ELSE NULL END,
            CASE WHEN t.transaction_type IN ('deposit','transfer_in','interest_credit','refund') THEN t.amount ELSE NULL END,
            v_opening_balance + SUM(
                CASE WHEN t.transaction_type IN ('deposit','transfer_in','interest_credit','refund') THEN t.amount ELSE -t.amount END
            ) OVER (ORDER BY t.transaction_date, t.transaction_id),
            t.transaction_type::TEXT,
            t.transaction_id
        FROM core.transactions t
        WHERE t.account_id = p_account_id
          AND t.transaction_date BETWEEN p_start_date AND p_end_date
          AND (p_include_fees OR t.transaction_type != 'fee')
    )
    SELECT * FROM opening UNION ALL SELECT * FROM txns ORDER BY 1;
END;
$$;

COMMENT ON FUNCTION core.generate_account_statement IS
    'Generates a bank statement with running balance. Usage: SELECT * FROM core.generate_account_statement(1001, ''2024-01-01'', ''2024-01-31'');';


-- Function: Dynamic SQL report builder — returns JSONB
CREATE OR REPLACE FUNCTION reporting.build_dynamic_report(
    p_report_type TEXT,
    p_group_by    TEXT DEFAULT 'branch',
    p_date_from   DATE DEFAULT (CURRENT_DATE - INTERVAL '1 year')::DATE,
    p_date_to     DATE DEFAULT CURRENT_DATE,
    p_min_amount  NUMERIC DEFAULT 0,
    p_limit       INT DEFAULT 100
) RETURNS JSONB
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_sql          TEXT;
    v_group_column TEXT;
    v_result       JSONB;
BEGIN
    v_group_column := CASE p_group_by
        WHEN 'branch'  THEN 'b.branch_name'
        WHEN 'product' THEN 'a.account_type::TEXT'
        WHEN 'region'  THEN 'b.state'
        WHEN 'month'   THEN $$TO_CHAR(t.transaction_date, 'YYYY-MM')$$
        ELSE NULL
    END;
    IF v_group_column IS NULL THEN
        RAISE EXCEPTION 'Invalid group_by: %. Valid: branch, product, region, month', p_group_by;
    END IF;

    IF p_report_type = 'branch_summary' THEN
        v_sql := format($q$
            SELECT jsonb_agg(row_data ORDER BY total_volume DESC) FROM (
                SELECT jsonb_build_object(
                    'group', %s, 'total_accounts', COUNT(DISTINCT a.account_id),
                    'total_customers', COUNT(DISTINCT a.customer_id),
                    'total_volume', SUM(t.amount), 'avg_transaction', ROUND(AVG(t.amount), 2),
                    'total_transactions', COUNT(t.transaction_id),
                    'net_flow', SUM(CASE WHEN t.transaction_type IN ('deposit','transfer_in') THEN t.amount ELSE -t.amount END)
                ) AS row_data, SUM(t.amount) AS total_volume
                FROM core.transactions t
                JOIN core.accounts a ON t.account_id = a.account_id
                JOIN core.branches b ON a.branch_id = b.branch_id
                WHERE t.transaction_date BETWEEN %L AND %L AND t.amount >= %s
                GROUP BY %s LIMIT %s
            ) sub$q$, v_group_column, p_date_from, p_date_to, p_min_amount, v_group_column, p_limit);

    ELSIF p_report_type = 'product_mix' THEN
        v_sql := format($q$
            SELECT jsonb_agg(row_data) FROM (
                SELECT jsonb_build_object(
                    'product', a.account_type, 'count', COUNT(*),
                    'total_balance', SUM(a.current_balance),
                    'avg_balance', ROUND(AVG(a.current_balance), 2),
                    'pct_of_total', ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2)
                ) AS row_data
                FROM core.accounts a WHERE a.opened_date BETWEEN %L AND %L
                GROUP BY a.account_type
            ) sub$q$, p_date_from, p_date_to);

    ELSIF p_report_type = 'risk_exposure' THEN
        v_sql := format($q$
            SELECT jsonb_agg(row_data ORDER BY total_exposure DESC) FROM (
                SELECT jsonb_build_object(
                    'loan_type', l.loan_type, 'total_loans', COUNT(*),
                    'total_exposure', SUM(l.remaining_balance),
                    'avg_rate', ROUND(AVG(l.interest_rate), 3),
                    'default_count', COUNT(*) FILTER (WHERE l.loan_status = 'defaulted'),
                    'default_rate', ROUND(COUNT(*) FILTER (WHERE l.loan_status = 'defaulted') * 100.0 / COUNT(*), 2),
                    'weighted_avg_rate', ROUND(SUM(l.remaining_balance * l.interest_rate) / NULLIF(SUM(l.remaining_balance), 0), 3)
                ) AS row_data, SUM(l.remaining_balance) AS total_exposure
                FROM core.loans l JOIN core.accounts a ON l.account_id = a.account_id
                WHERE l.start_date BETWEEN %L AND %L GROUP BY l.loan_type
            ) sub$q$, p_date_from, p_date_to);
    ELSE
        RAISE EXCEPTION 'Unknown report type: %', p_report_type;
    END IF;

    EXECUTE v_sql INTO v_result;

    RETURN jsonb_build_object(
        'report_type', p_report_type, 'group_by', p_group_by,
        'date_range', jsonb_build_object('from', p_date_from, 'to', p_date_to),
        'generated_at', NOW(), 'data', COALESCE(v_result, '[]'::JSONB)
    );
END;
$$;

COMMENT ON FUNCTION reporting.build_dynamic_report IS
    'Generates JSON reports with dynamic grouping and parameterized filters.';


-- **************************************************************************
-- SECTION 5: BATCH INTEREST CALCULATION
-- **************************************************************************

CREATE OR REPLACE PROCEDURE core.accrue_monthly_interest(
    p_accrual_date DATE DEFAULT CURRENT_DATE,
    p_dry_run      BOOLEAN DEFAULT FALSE
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_rec            RECORD;
    v_total_interest NUMERIC := 0;
    v_accounts_count INT := 0;
    v_start_time     TIMESTAMPTZ := clock_timestamp();
BEGIN
    RAISE NOTICE '[%] Interest accrual starting (dry_run: %)...', clock_timestamp(), p_dry_run;

    FOR v_rec IN
        SELECT a.account_id, a.current_balance, a.interest_rate,
               ROUND(a.current_balance * (a.interest_rate / 100.0 / 12), 2) AS monthly_interest
        FROM core.accounts a
        WHERE a.account_status = 'active'
          AND a.account_type IN ('savings', 'money_market', 'cd')
          AND a.current_balance > 0 AND a.interest_rate > 0
        ORDER BY a.account_id
        FOR UPDATE OF a
    LOOP
        IF NOT p_dry_run THEN
            UPDATE core.accounts SET current_balance = current_balance + v_rec.monthly_interest, updated_at = NOW()
            WHERE account_id = v_rec.account_id;

            INSERT INTO core.transactions (account_id, transaction_type, amount, description, transaction_date, status)
            VALUES (v_rec.account_id, 'interest_credit', v_rec.monthly_interest,
                    format('Monthly interest accrual @ %s%% APR for %s', v_rec.interest_rate, TO_CHAR(p_accrual_date, 'Mon YYYY')),
                    p_accrual_date, 'completed');
        END IF;

        v_total_interest := v_total_interest + v_rec.monthly_interest;
        v_accounts_count := v_accounts_count + 1;
    END LOOP;

    RAISE NOTICE '[%] Interest accrual complete — accounts: %, total: $%, duration: %',
        clock_timestamp(), v_accounts_count, v_total_interest, clock_timestamp() - v_start_time;
    IF p_dry_run THEN RAISE NOTICE 'DRY RUN — no changes committed.'; END IF;
END;
$$;


-- **************************************************************************
-- SECTION 6: FRAUD ALERT PROCESSING
-- **************************************************************************

CREATE OR REPLACE PROCEDURE core.process_fraud_scan(
    p_lookback_hours   INT DEFAULT 24,
    p_velocity_limit   INT DEFAULT 5,
    p_amount_threshold NUMERIC DEFAULT 50000
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_start_time   TIMESTAMPTZ := clock_timestamp();
    v_alerts_count INT := 0;
    v_rec          RECORD;
BEGIN
    RAISE NOTICE '[%] Fraud scan starting (lookback: %h)...', clock_timestamp(), p_lookback_hours;

    -- Scan 1: Velocity + Amount
    FOR v_rec IN
        SELECT t.account_id, COUNT(*) AS txn_count, SUM(t.amount) AS total_amount, MAX(t.transaction_id) AS latest_txn_id
        FROM core.transactions t
        WHERE t.transaction_date >= NOW() - (p_lookback_hours || ' hours')::INTERVAL
        GROUP BY t.account_id
        HAVING COUNT(*) > p_velocity_limit OR SUM(t.amount) > p_amount_threshold
    LOOP
        INSERT INTO core.fraud_alerts (account_id, alert_type, severity, description, transaction_id, detected_at, status)
        VALUES (
            v_rec.account_id,
            CASE WHEN v_rec.txn_count > p_velocity_limit AND v_rec.total_amount > p_amount_threshold THEN 'velocity_and_amount'
                 WHEN v_rec.txn_count > p_velocity_limit THEN 'high_velocity' ELSE 'high_amount' END,
            CASE WHEN v_rec.total_amount > p_amount_threshold * 2 THEN 'critical'
                 WHEN v_rec.txn_count > p_velocity_limit * 2 THEN 'high' ELSE 'medium' END,
            format('Account %s: %s txns totaling $%s in %sh', v_rec.account_id, v_rec.txn_count, v_rec.total_amount, p_lookback_hours),
            v_rec.latest_txn_id, NOW(), 'new'
        ) ON CONFLICT (account_id, alert_type, detected_at::DATE)
          DO UPDATE SET description = EXCLUDED.description, severity = EXCLUDED.severity;
        v_alerts_count := v_alerts_count + 1;
    END LOOP;

    -- Scan 2: Structuring detection
    FOR v_rec IN
        SELECT t.account_id, COUNT(*) AS cnt, SUM(t.amount) AS total
        FROM core.transactions t
        WHERE t.transaction_date >= NOW() - (p_lookback_hours || ' hours')::INTERVAL
          AND t.amount BETWEEN 9000 AND 9999
          AND t.transaction_type IN ('deposit', 'withdrawal')
        GROUP BY t.account_id HAVING COUNT(*) >= 2
    LOOP
        INSERT INTO core.fraud_alerts (account_id, alert_type, severity, description, detected_at, status)
        VALUES (v_rec.account_id, 'structuring', 'high',
                format('Potential structuring: %s txns near $10K totaling $%s', v_rec.cnt, v_rec.total),
                NOW(), 'new')
        ON CONFLICT (account_id, alert_type, detected_at::DATE) DO NOTHING;
        v_alerts_count := v_alerts_count + 1;
    END LOOP;

    RAISE NOTICE '[%] Fraud scan complete — % alerts in %', clock_timestamp(), v_alerts_count, clock_timestamp() - v_start_time;
END;
$$;

COMMENT ON PROCEDURE core.process_fraud_scan IS
    'Scans for suspicious transaction patterns and generates fraud alerts.';


-- **************************************************************************
-- SECTION 7: ACCOUNT LIFECYCLE MANAGEMENT
-- **************************************************************************

CREATE OR REPLACE PROCEDURE core.close_dormant_accounts(
    p_inactivity_days INT DEFAULT 365,
    p_min_balance     NUMERIC DEFAULT 0,
    p_dry_run         BOOLEAN DEFAULT TRUE
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_rec           RECORD;
    v_count         INT := 0;
    v_total_balance NUMERIC := 0;
BEGIN
    FOR v_rec IN
        SELECT a.account_id, a.account_number, a.current_balance,
               MAX(t.transaction_date)::DATE AS last_activity,
               CURRENT_DATE - MAX(t.transaction_date)::DATE AS days_inactive
        FROM core.accounts a
        LEFT JOIN core.transactions t ON a.account_id = t.account_id
        WHERE a.account_status = 'active'
        GROUP BY a.account_id, a.account_number, a.current_balance
        HAVING CURRENT_DATE - MAX(t.transaction_date)::DATE > p_inactivity_days
           AND a.current_balance <= p_min_balance
    LOOP
        IF NOT p_dry_run THEN
            UPDATE core.accounts SET account_status = 'dormant', updated_at = NOW()
            WHERE account_id = v_rec.account_id;

            INSERT INTO core.audit_log (table_name, record_id, action, old_values, new_values)
            VALUES ('accounts', v_rec.account_id, 'STATUS_CHANGE',
                jsonb_build_object('status', 'active'),
                jsonb_build_object('status', 'dormant', 'reason', 'Automated — ' || v_rec.days_inactive || ' days inactive',
                    'last_activity', v_rec.last_activity, 'balance', v_rec.current_balance));
        END IF;
        v_count := v_count + 1;
        v_total_balance := v_total_balance + v_rec.current_balance;
    END LOOP;

    RAISE NOTICE 'Dormancy scan: % accounts flagged, balance: $% (dry_run: %)', v_count, v_total_balance, p_dry_run;
END;
$$;


-- **************************************************************************
-- SECTION 8: CUSTOMER PORTFOLIO SUMMARY (TABLE-RETURNING FUNCTION)
-- **************************************************************************

CREATE OR REPLACE FUNCTION reporting.customer_portfolio_summary(
    p_customer_id INT
) RETURNS TABLE (category TEXT, metric TEXT, value TEXT)
LANGUAGE plpgsql STABLE
AS $$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM core.customers WHERE customer_id = p_customer_id) THEN
        RAISE EXCEPTION 'Customer % not found', p_customer_id;
    END IF;

    RETURN QUERY SELECT 'Personal'::TEXT, 'Name'::TEXT,
        (c.first_name || ' ' || c.last_name)::TEXT FROM core.customers c WHERE c.customer_id = p_customer_id;

    RETURN QUERY SELECT 'Personal', 'Member Since',
        TO_CHAR(c.created_at, 'Mon DD, YYYY') FROM core.customers c WHERE c.customer_id = p_customer_id;

    RETURN QUERY SELECT 'Accounts', 'Total Accounts', COUNT(*)::TEXT
        FROM core.accounts a WHERE a.customer_id = p_customer_id;

    RETURN QUERY SELECT 'Accounts', 'Total Balance',
        '$' || TO_CHAR(SUM(current_balance), 'FM999,999,999.00')
        FROM core.accounts a WHERE a.customer_id = p_customer_id;

    RETURN QUERY SELECT 'Accounts', a.account_type::TEXT || ' (' || a.account_number || ')',
        '$' || TO_CHAR(a.current_balance, 'FM999,999,999.00')
        FROM core.accounts a WHERE a.customer_id = p_customer_id ORDER BY a.current_balance DESC;

    RETURN QUERY SELECT 'Activity', 'Total Transactions', COUNT(*)::TEXT
        FROM core.transactions t JOIN core.accounts a ON t.account_id = a.account_id
        WHERE a.customer_id = p_customer_id;

    RETURN QUERY SELECT 'Activity', 'Last Transaction',
        TO_CHAR(MAX(t.transaction_date), 'Mon DD, YYYY HH24:MI')
        FROM core.transactions t JOIN core.accounts a ON t.account_id = a.account_id
        WHERE a.customer_id = p_customer_id;

    RETURN QUERY SELECT 'Loans', 'Active Loans', COUNT(*)::TEXT
        FROM core.loans l JOIN core.accounts a ON l.account_id = a.account_id
        WHERE a.customer_id = p_customer_id AND l.loan_status = 'active';

    RETURN QUERY SELECT 'Loans', 'Total Outstanding',
        '$' || TO_CHAR(COALESCE(SUM(l.remaining_balance), 0), 'FM999,999,999.00')
        FROM core.loans l JOIN core.accounts a ON l.account_id = a.account_id
        WHERE a.customer_id = p_customer_id AND l.loan_status = 'active';

    RETURN QUERY SELECT 'Credit', 'Latest Score', cs.credit_score::TEXT
        FROM core.credit_scores cs WHERE cs.customer_id = p_customer_id
        ORDER BY cs.score_date DESC LIMIT 1;
END;
$$;

COMMENT ON FUNCTION reporting.customer_portfolio_summary IS
    'Returns formatted customer portfolio overview. Usage: SELECT * FROM reporting.customer_portfolio_summary(1001);';


-- ============================================================================
-- END OF STORED PROCEDURES & FUNCTIONS
-- ============================================================================
-- Procedures: transfer_funds, run_full_pipeline, accrue_monthly_interest,
--             process_fraud_scan, close_dormant_accounts
-- Functions:  generate_account_number, calculate_compound_interest, mask_pii,
--             generate_account_statement, build_dynamic_report,
--             customer_portfolio_summary
-- Skills:     PL/pgSQL, TRY-CATCH error handling, cursor FOR loops,
--             dynamic SQL (format + EXECUTE), JSONB return types,
--             table-returning functions, batch processing with FOR UPDATE,
--             SCD Type-2 merge logic, parameterized business rules,
--             deadlock prevention via ordered locking
-- ============================================================================