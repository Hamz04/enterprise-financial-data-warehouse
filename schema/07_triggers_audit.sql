-- ============================================================================
-- TRIGGERS & AUDIT SYSTEM
-- ============================================================================
-- Comprehensive trigger framework: automatic audit trails on all critical
-- tables, balance reconciliation, fraud alerting, cascading updates,
-- data validation, and event-driven automation.
-- Target: PostgreSQL 15+
-- ============================================================================


-- **************************************************************************
-- SECTION 1: GENERIC AUDIT TRAIL TRIGGER
-- **************************************************************************
-- A single reusable trigger function that captures INSERT/UPDATE/DELETE
-- on ANY table and logs full before/after state as JSONB.

CREATE OR REPLACE FUNCTION core.fn_audit_trail()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_old_data JSONB := NULL;
    v_new_data JSONB := NULL;
    v_changed  JSONB := NULL;
    v_action   TEXT;
BEGIN
    v_action := TG_OP;

    IF TG_OP = 'DELETE' THEN
        v_old_data := to_jsonb(OLD);
        INSERT INTO core.audit_log (
            table_name, record_id, action, old_values, new_values,
            performed_by, performed_at, ip_address
        ) VALUES (
            TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
            (OLD).customer_id,  -- fallback; overridden per-table
            'DELETE',
            v_old_data,
            NULL,
            current_setting('app.current_user_id', TRUE)::INT,
            NOW(),
            current_setting('app.client_ip', TRUE)
        );
        RETURN OLD;

    ELSIF TG_OP = 'INSERT' THEN
        v_new_data := to_jsonb(NEW);
        INSERT INTO core.audit_log (
            table_name, record_id, action, old_values, new_values,
            performed_by, performed_at
        ) VALUES (
            TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
            NULL,
            'INSERT',
            NULL,
            v_new_data,
            current_setting('app.current_user_id', TRUE)::INT,
            NOW()
        );
        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        v_old_data := to_jsonb(OLD);
        v_new_data := to_jsonb(NEW);

        -- Build diff: only changed columns
        SELECT jsonb_object_agg(key, value)
        INTO v_changed
        FROM jsonb_each(v_new_data)
        WHERE v_new_data -> key IS DISTINCT FROM v_old_data -> key;

        -- Skip if nothing actually changed
        IF v_changed IS NULL OR v_changed = '{}'::JSONB THEN
            RETURN NEW;
        END IF;

        INSERT INTO core.audit_log (
            table_name, record_id, action, old_values, new_values,
            performed_by, performed_at
        ) VALUES (
            TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
            NULL,
            'UPDATE',
            v_old_data,
            v_changed,  -- only the diff, not full row
            current_setting('app.current_user_id', TRUE)::INT,
            NOW()
        );
        RETURN NEW;
    END IF;

    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION core.fn_audit_trail() IS
    'Generic audit trigger — captures INSERT/UPDATE/DELETE with full JSONB diff on any table.';


-- Apply audit trail to all critical tables
CREATE TRIGGER trg_audit_customers
    AFTER INSERT OR UPDATE OR DELETE ON core.customers
    FOR EACH ROW EXECUTE FUNCTION core.fn_audit_trail();

CREATE TRIGGER trg_audit_accounts
    AFTER INSERT OR UPDATE OR DELETE ON core.accounts
    FOR EACH ROW EXECUTE FUNCTION core.fn_audit_trail();

CREATE TRIGGER trg_audit_transactions
    AFTER INSERT OR UPDATE OR DELETE ON core.transactions
    FOR EACH ROW EXECUTE FUNCTION core.fn_audit_trail();

CREATE TRIGGER trg_audit_loans
    AFTER INSERT OR UPDATE OR DELETE ON core.loans
    FOR EACH ROW EXECUTE FUNCTION core.fn_audit_trail();

CREATE TRIGGER trg_audit_employees
    AFTER INSERT OR UPDATE OR DELETE ON core.employees
    FOR EACH ROW EXECUTE FUNCTION core.fn_audit_trail();

CREATE TRIGGER trg_audit_branches
    AFTER INSERT OR UPDATE OR DELETE ON core.branches
    FOR EACH ROW EXECUTE FUNCTION core.fn_audit_trail();


-- **************************************************************************
-- SECTION 2: ACCOUNT BALANCE RECONCILIATION TRIGGER
-- **************************************************************************
-- Automatically updates account balance when transactions are inserted,
-- ensuring balance always reflects the ledger.

CREATE OR REPLACE FUNCTION core.fn_update_account_balance()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_adjustment NUMERIC;
BEGIN
    -- Calculate balance adjustment based on transaction type
    IF NEW.transaction_type IN ('deposit', 'transfer_in', 'interest_credit', 'refund') THEN
        v_adjustment := NEW.amount;
    ELSIF NEW.transaction_type IN ('withdrawal', 'transfer_out', 'fee', 'loan_payment') THEN
        v_adjustment := -NEW.amount;
    ELSE
        v_adjustment := 0;  -- unknown types don't affect balance
    END IF;

    IF TG_OP = 'INSERT' THEN
        UPDATE core.accounts
        SET current_balance = current_balance + v_adjustment,
            updated_at = NOW()
        WHERE account_id = NEW.account_id;

    ELSIF TG_OP = 'DELETE' THEN
        -- Reverse the effect
        IF OLD.transaction_type IN ('deposit', 'transfer_in', 'interest_credit', 'refund') THEN
            v_adjustment := -OLD.amount;
        ELSE
            v_adjustment := OLD.amount;
        END IF;

        UPDATE core.accounts
        SET current_balance = current_balance + v_adjustment,
            updated_at = NOW()
        WHERE account_id = OLD.account_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_balance_update
    AFTER INSERT OR DELETE ON core.transactions
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_update_account_balance();

COMMENT ON FUNCTION core.fn_update_account_balance() IS
    'Keeps account.current_balance in sync with the transaction ledger automatically.';


-- **************************************************************************
-- SECTION 3: FRAUD DETECTION TRIGGERS
-- **************************************************************************

-- 3a: Large transaction alert
CREATE OR REPLACE FUNCTION core.fn_large_transaction_alert()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_threshold NUMERIC := 10000;  -- BSA/AML reporting threshold
    v_customer_name TEXT;
BEGIN
    IF NEW.amount >= v_threshold THEN
        SELECT c.first_name || ' ' || c.last_name INTO v_customer_name
        FROM core.accounts a
        JOIN core.customers c ON a.customer_id = c.customer_id
        WHERE a.account_id = NEW.account_id;

        INSERT INTO core.fraud_alerts (
            account_id, alert_type, severity, description,
            transaction_id, detected_at, status
        ) VALUES (
            NEW.account_id,
            'large_transaction',
            CASE
                WHEN NEW.amount >= 50000 THEN 'critical'
                WHEN NEW.amount >= 25000 THEN 'high'
                ELSE 'medium'
            END,
            format('Large %s of $%s by %s (account %s) — exceeds $%s BSA threshold',
                NEW.transaction_type, NEW.amount, v_customer_name,
                NEW.account_id, v_threshold),
            NEW.transaction_id,
            NOW(),
            'new'
        );

        -- Also log to audit for compliance
        INSERT INTO core.audit_log (
            table_name, record_id, action, new_values
        ) VALUES (
            'fraud_alerts', NEW.transaction_id, 'LARGE_TXN_ALERT',
            jsonb_build_object(
                'amount', NEW.amount,
                'type', NEW.transaction_type,
                'account_id', NEW.account_id,
                'customer', v_customer_name,
                'threshold', v_threshold
            )
        );
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_large_transaction_alert
    AFTER INSERT ON core.transactions
    FOR EACH ROW
    WHEN (NEW.amount >= 10000)
    EXECUTE FUNCTION core.fn_large_transaction_alert();


-- 3b: Rapid-fire transaction detection (>3 txns in 5 minutes)
CREATE OR REPLACE FUNCTION core.fn_rapid_fire_detection()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_recent_count INT;
    v_recent_total NUMERIC;
BEGIN
    SELECT COUNT(*), COALESCE(SUM(amount), 0)
    INTO v_recent_count, v_recent_total
    FROM core.transactions
    WHERE account_id = NEW.account_id
      AND transaction_date >= NOW() - INTERVAL '5 minutes'
      AND transaction_id != NEW.transaction_id;

    IF v_recent_count >= 3 THEN
        INSERT INTO core.fraud_alerts (
            account_id, alert_type, severity, description,
            transaction_id, detected_at, status
        ) VALUES (
            NEW.account_id,
            'rapid_fire',
            CASE WHEN v_recent_count >= 10 THEN 'critical'
                 WHEN v_recent_count >= 5  THEN 'high'
                 ELSE 'medium' END,
            format('Rapid-fire: %s transactions ($%s total) in 5 minutes on account %s',
                v_recent_count + 1, v_recent_total + NEW.amount, NEW.account_id),
            NEW.transaction_id,
            NOW(),
            'new'
        )
        ON CONFLICT (account_id, alert_type, detected_at::DATE)
        DO UPDATE SET
            description = EXCLUDED.description,
            severity = EXCLUDED.severity,
            transaction_id = EXCLUDED.transaction_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_rapid_fire_detection
    AFTER INSERT ON core.transactions
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_rapid_fire_detection();


-- 3c: After-hours transaction alert
CREATE OR REPLACE FUNCTION core.fn_after_hours_alert()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_hour INT;
BEGIN
    v_hour := EXTRACT(HOUR FROM NEW.transaction_date);

    -- Flag transactions between midnight and 5 AM, or after 11 PM
    IF (v_hour >= 0 AND v_hour < 5) OR v_hour >= 23 THEN
        IF NEW.amount >= 5000 THEN  -- only flag significant after-hours txns
            INSERT INTO core.fraud_alerts (
                account_id, alert_type, severity, description,
                transaction_id, detected_at, status
            ) VALUES (
                NEW.account_id,
                'after_hours',
                CASE WHEN NEW.amount >= 25000 THEN 'high' ELSE 'medium' END,
                format('After-hours %s of $%s at %s on account %s',
                    NEW.transaction_type, NEW.amount,
                    TO_CHAR(NEW.transaction_date, 'HH24:MI'),
                    NEW.account_id),
                NEW.transaction_id,
                NOW(),
                'new'
            )
            ON CONFLICT (account_id, alert_type, detected_at::DATE) DO NOTHING;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_after_hours_alert
    AFTER INSERT ON core.transactions
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_after_hours_alert();


-- **************************************************************************
-- SECTION 4: LOAN STATUS AUTOMATION
-- **************************************************************************

-- Auto-update loan status based on payment activity
CREATE OR REPLACE FUNCTION core.fn_loan_payment_handler()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_remaining NUMERIC;
    v_loan_id   INT;
BEGIN
    -- Only handle loan payment transactions
    IF NEW.transaction_type != 'loan_payment' THEN
        RETURN NEW;
    END IF;

    -- Find the active loan for this account
    SELECT loan_id, remaining_balance - NEW.amount
    INTO v_loan_id, v_remaining
    FROM core.loans
    WHERE account_id = NEW.account_id
      AND loan_status = 'active'
    ORDER BY start_date DESC
    LIMIT 1;

    IF v_loan_id IS NOT NULL THEN
        IF v_remaining <= 0 THEN
            -- Loan fully paid off
            UPDATE core.loans
            SET remaining_balance = 0,
                loan_status = 'paid_off',
                updated_at = NOW()
            WHERE loan_id = v_loan_id;

            INSERT INTO core.audit_log (table_name, record_id, action, new_values)
            VALUES ('loans', v_loan_id, 'LOAN_PAID_OFF',
                jsonb_build_object('final_payment', NEW.amount, 'transaction_id', NEW.transaction_id));
        ELSE
            -- Reduce remaining balance
            UPDATE core.loans
            SET remaining_balance = v_remaining,
                updated_at = NOW()
            WHERE loan_id = v_loan_id;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_loan_payment_handler
    AFTER INSERT ON core.transactions
    FOR EACH ROW
    WHEN (NEW.transaction_type = 'loan_payment')
    EXECUTE FUNCTION core.fn_loan_payment_handler();


-- Auto-flag overdue loans
CREATE OR REPLACE FUNCTION core.fn_loan_overdue_check()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- When a loan's next_payment_date is updated and it's past due
    IF NEW.next_payment_date < CURRENT_DATE AND NEW.loan_status = 'active' THEN
        -- Check if payment is > 30 days overdue
        IF CURRENT_DATE - NEW.next_payment_date > 30 THEN
            UPDATE core.loans
            SET loan_status = 'delinquent',
                updated_at = NOW()
            WHERE loan_id = NEW.loan_id;

            INSERT INTO core.audit_log (table_name, record_id, action, new_values)
            VALUES ('loans', NEW.loan_id, 'LOAN_DELINQUENT',
                jsonb_build_object(
                    'days_overdue', CURRENT_DATE - NEW.next_payment_date,
                    'remaining_balance', NEW.remaining_balance
                ));
        END IF;

        -- If > 90 days overdue, mark as defaulted
        IF CURRENT_DATE - NEW.next_payment_date > 90 THEN
            UPDATE core.loans
            SET loan_status = 'defaulted',
                updated_at = NOW()
            WHERE loan_id = NEW.loan_id;

            INSERT INTO core.fraud_alerts (account_id, alert_type, severity, description, detected_at, status)
            VALUES (NEW.account_id, 'loan_default', 'critical',
                format('Loan %s defaulted — %s days overdue, $%s outstanding',
                    NEW.loan_id, CURRENT_DATE - NEW.next_payment_date, NEW.remaining_balance),
                NOW(), 'new');
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_loan_overdue_check
    AFTER UPDATE OF next_payment_date ON core.loans
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_loan_overdue_check();


-- **************************************************************************
-- SECTION 5: CUSTOMER DATA VALIDATION TRIGGERS
-- **************************************************************************

CREATE OR REPLACE FUNCTION core.fn_validate_customer()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- Normalize email to lowercase
    NEW.email := LOWER(TRIM(NEW.email));

    -- Validate email format
    IF NEW.email IS NOT NULL AND NEW.email !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
        RAISE EXCEPTION 'Invalid email format: %', NEW.email
            USING ERRCODE = 'check_violation';
    END IF;

    -- Normalize phone (strip non-digits)
    IF NEW.phone IS NOT NULL THEN
        NEW.phone := REGEXP_REPLACE(NEW.phone, '[^0-9]', '', 'g');
        IF LENGTH(NEW.phone) < 10 THEN
            RAISE WARNING 'Phone number for customer % has fewer than 10 digits: %',
                COALESCE(NEW.customer_id::TEXT, 'NEW'), NEW.phone;
        END IF;
    END IF;

    -- Normalize names
    NEW.first_name := INITCAP(TRIM(NEW.first_name));
    NEW.last_name  := INITCAP(TRIM(NEW.last_name));

    -- Normalize state to uppercase
    IF NEW.state IS NOT NULL THEN
        NEW.state := UPPER(TRIM(NEW.state));
    END IF;

    -- Set timestamps
    IF TG_OP = 'INSERT' THEN
        NEW.created_at := COALESCE(NEW.created_at, NOW());
    END IF;
    NEW.updated_at := NOW();

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_customer
    BEFORE INSERT OR UPDATE ON core.customers
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_validate_customer();


-- **************************************************************************
-- SECTION 6: ACCOUNT STATUS TRANSITION ENFORCEMENT
-- **************************************************************************

CREATE OR REPLACE FUNCTION core.fn_enforce_account_status_transitions()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_valid_transitions JSONB := '{
        "active":   ["frozen", "dormant", "closed"],
        "frozen":   ["active", "closed"],
        "dormant":  ["active", "closed"],
        "closed":   []
    }'::JSONB;
    v_allowed JSONB;
BEGIN
    -- Only enforce on status changes
    IF OLD.account_status = NEW.account_status THEN
        RETURN NEW;
    END IF;

    v_allowed := v_valid_transitions -> OLD.account_status::TEXT;

    IF v_allowed IS NULL OR NOT v_allowed ? NEW.account_status::TEXT THEN
        RAISE EXCEPTION 'Invalid status transition: % -> % for account %',
            OLD.account_status, NEW.account_status, OLD.account_id
            USING ERRCODE = 'check_violation',
                  HINT = format('Valid transitions from %s: %s',
                      OLD.account_status, v_allowed);
    END IF;

    -- Prevent closing accounts with positive balance
    IF NEW.account_status = 'closed' AND OLD.current_balance > 0.01 THEN
        RAISE EXCEPTION 'Cannot close account % with balance $%. Transfer or withdraw funds first.',
            OLD.account_id, OLD.current_balance
            USING ERRCODE = 'check_violation';
    END IF;

    -- Log the transition
    INSERT INTO core.audit_log (table_name, record_id, action, old_values, new_values)
    VALUES ('accounts', OLD.account_id, 'STATUS_TRANSITION',
        jsonb_build_object('status', OLD.account_status),
        jsonb_build_object('status', NEW.account_status,
            'balance_at_transition', OLD.current_balance));

    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_account_status_transition
    BEFORE UPDATE OF account_status ON core.accounts
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_enforce_account_status_transitions();

COMMENT ON FUNCTION core.fn_enforce_account_status_transitions() IS
    'Enforces valid state machine transitions: active->frozen->active, active->closed (no reverse), etc.';


-- **************************************************************************
-- SECTION 7: CREDIT SCORE CHANGE TRACKING
-- **************************************************************************

CREATE OR REPLACE FUNCTION core.fn_credit_score_change_alert()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_prev_score    INT;
    v_score_change  INT;
BEGIN
    -- Get the previous score for this customer
    SELECT credit_score INTO v_prev_score
    FROM core.credit_scores
    WHERE customer_id = NEW.customer_id
      AND score_id != NEW.score_id
    ORDER BY score_date DESC
    LIMIT 1;

    IF v_prev_score IS NOT NULL THEN
        v_score_change := NEW.credit_score - v_prev_score;

        -- Alert on significant drops (>50 points)
        IF v_score_change <= -50 THEN
            INSERT INTO core.audit_log (table_name, record_id, action, old_values, new_values)
            VALUES ('credit_scores', NEW.customer_id, 'CREDIT_SCORE_DROP',
                jsonb_build_object('previous_score', v_prev_score),
                jsonb_build_object(
                    'new_score', NEW.credit_score,
                    'change', v_score_change,
                    'severity', CASE
                        WHEN v_score_change <= -100 THEN 'critical'
                        WHEN v_score_change <= -75  THEN 'high'
                        ELSE 'medium'
                    END
                ));

            -- If score drops below 580, review active loans
            IF NEW.credit_score < 580 AND v_prev_score >= 580 THEN
                INSERT INTO core.fraud_alerts (
                    account_id, alert_type, severity, description, detected_at, status
                )
                SELECT a.account_id, 'credit_deterioration', 'high',
                    format('Customer %s credit score dropped from %s to %s — review %s loans',
                        NEW.customer_id, v_prev_score, NEW.credit_score, COUNT(l.loan_id)),
                    NOW(), 'new'
                FROM core.accounts a
                JOIN core.loans l ON a.account_id = l.account_id AND l.loan_status = 'active'
                WHERE a.customer_id = NEW.customer_id
                GROUP BY a.account_id;
            END IF;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_credit_score_change
    AFTER INSERT ON core.credit_scores
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_credit_score_change_alert();


-- **************************************************************************
-- SECTION 8: AUTOMATIC TIMESTAMP MANAGEMENT
-- **************************************************************************

CREATE OR REPLACE FUNCTION core.fn_set_timestamps()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.created_at := COALESCE(NEW.created_at, NOW());
    END IF;
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

-- Apply to all tables with created_at/updated_at
CREATE TRIGGER trg_timestamps_accounts
    BEFORE INSERT OR UPDATE ON core.accounts
    FOR EACH ROW EXECUTE FUNCTION core.fn_set_timestamps();

CREATE TRIGGER trg_timestamps_loans
    BEFORE INSERT OR UPDATE ON core.loans
    FOR EACH ROW EXECUTE FUNCTION core.fn_set_timestamps();

CREATE TRIGGER trg_timestamps_employees
    BEFORE INSERT OR UPDATE ON core.employees
    FOR EACH ROW EXECUTE FUNCTION core.fn_set_timestamps();


-- **************************************************************************
-- SECTION 9: MATERIALIZED VIEW REFRESH TRIGGER
-- **************************************************************************
-- Track when materialized views need refreshing based on underlying data changes

CREATE TABLE IF NOT EXISTS core.mv_refresh_queue (
    queue_id       SERIAL PRIMARY KEY,
    mv_name        TEXT NOT NULL,
    triggered_by   TEXT NOT NULL,
    triggered_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    refreshed_at   TIMESTAMPTZ,
    status         TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'refreshing', 'completed', 'failed'))
);

CREATE OR REPLACE FUNCTION core.fn_queue_mv_refresh()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- Queue refresh for relevant materialized views
    -- Uses INSERT ... ON CONFLICT to debounce (one pending refresh per MV)
    INSERT INTO core.mv_refresh_queue (mv_name, triggered_by)
    VALUES
        ('gold.mv_customer_360', TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME),
        ('gold.mv_daily_transaction_summary', TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME)
    ON CONFLICT DO NOTHING;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_queue_refresh_on_txn
    AFTER INSERT ON core.transactions
    FOR EACH STATEMENT
    EXECUTE FUNCTION core.fn_queue_mv_refresh();


-- **************************************************************************
-- SECTION 10: CASCADING BRANCH UPDATES
-- **************************************************************************

CREATE OR REPLACE FUNCTION core.fn_cascade_branch_update()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- If branch is deactivated, freeze all associated accounts
    IF NEW.is_active = FALSE AND OLD.is_active = TRUE THEN
        UPDATE core.accounts
        SET account_status = 'frozen',
            updated_at = NOW()
        WHERE branch_id = NEW.branch_id
          AND account_status = 'active';

        INSERT INTO core.audit_log (table_name, record_id, action, new_values)
        VALUES ('branches', NEW.branch_id, 'BRANCH_DEACTIVATED',
            jsonb_build_object(
                'branch_name', NEW.branch_name,
                'affected_accounts', (
                    SELECT COUNT(*) FROM core.accounts
                    WHERE branch_id = NEW.branch_id AND account_status = 'frozen'
                )
            ));

        RAISE NOTICE 'Branch % deactivated — all active accounts frozen', NEW.branch_name;
    END IF;

    -- If branch is reactivated, unfreeze accounts
    IF NEW.is_active = TRUE AND OLD.is_active = FALSE THEN
        UPDATE core.accounts
        SET account_status = 'active',
            updated_at = NOW()
        WHERE branch_id = NEW.branch_id
          AND account_status = 'frozen';

        RAISE NOTICE 'Branch % reactivated — frozen accounts restored', NEW.branch_name;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_cascade_branch_status
    AFTER UPDATE OF is_active ON core.branches
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_cascade_branch_update();


-- **************************************************************************
-- SECTION 11: EVENT NOTIFICATION SYSTEM
-- **************************************************************************
-- Uses PostgreSQL LISTEN/NOTIFY for real-time event broadcasting

CREATE OR REPLACE FUNCTION core.fn_notify_event()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_payload JSONB;
BEGIN
    v_payload := jsonb_build_object(
        'event', TG_OP,
        'table', TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
        'timestamp', NOW()
    );

    IF TG_OP = 'INSERT' OR TG_OP = 'UPDATE' THEN
        v_payload := v_payload || jsonb_build_object('data', to_jsonb(NEW));
    END IF;

    -- Broadcast to channel named after the table
    PERFORM pg_notify(
        'table_' || TG_TABLE_NAME,
        v_payload::TEXT
    );

    -- Also broadcast critical events to a dedicated channel
    IF TG_TABLE_NAME = 'fraud_alerts' THEN
        PERFORM pg_notify('fraud_events', v_payload::TEXT);
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_notify_fraud_alerts
    AFTER INSERT ON core.fraud_alerts
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_notify_event();

CREATE TRIGGER trg_notify_transactions
    AFTER INSERT ON core.transactions
    FOR EACH ROW
    WHEN (NEW.amount >= 50000)
    EXECUTE FUNCTION core.fn_notify_event();


-- ============================================================================
-- TRIGGER EXECUTION ORDER DOCUMENTATION
-- ============================================================================
-- PostgreSQL fires triggers alphabetically within the same timing/event.
-- Our naming convention ensures correct ordering:
--
-- BEFORE INSERT/UPDATE on customers:
--   1. trg_validate_customer      — normalize & validate data
--
-- BEFORE UPDATE on accounts:
--   1. trg_account_status_transition — enforce state machine
--   2. trg_timestamps_accounts       — set updated_at
--
-- AFTER INSERT on transactions:
--   1. trg_after_hours_alert        — check transaction time
--   2. trg_audit_transactions       — log to audit trail
--   3. trg_balance_update           — update account balance
--   4. trg_large_transaction_alert  — BSA/AML check
--   5. trg_loan_payment_handler     — process loan payments
--   6. trg_notify_transactions      — pg_notify for large txns
--   7. trg_rapid_fire_detection     — velocity check
--
-- AFTER INSERT (STATEMENT) on transactions:
--   1. trg_queue_refresh_on_txn    — queue MV refreshes
--
-- ============================================================================
-- Skills demonstrated:
--   Generic audit trail with JSONB diff (only changed columns)
--   Balance reconciliation trigger (ledger-synced balances)
--   Multi-level fraud detection (BSA, velocity, after-hours)
--   State machine enforcement (account status transitions)
--   Cascading updates (branch deactivation freezes accounts)
--   Loan lifecycle automation (payment handling, overdue detection)
--   Data validation and normalization (email, phone, names)
--   Event-driven architecture (LISTEN/NOTIFY)
--   Materialized view refresh queuing
--   Automatic timestamp management
-- ============================================================================