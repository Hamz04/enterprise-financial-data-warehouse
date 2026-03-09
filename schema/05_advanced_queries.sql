-- ============================================================================
-- ADVANCED ANALYTICAL QUERIES — 35+ Production-Grade SQL Patterns
-- ============================================================================
-- Demonstrates: Window Functions, Recursive CTEs, Pivots, RFM Segmentation,
-- Cohort Analysis, Fraud Detection, Time-Series, Gap Analysis, Running Totals,
-- GROUPING SETS, LATERAL joins, and more.
-- Target: PostgreSQL 15+
-- ============================================================================

-- **************************************************************************
-- SECTION 1: WINDOW FUNCTIONS — RANKING, RUNNING TOTALS, MOVING AVERAGES
-- **************************************************************************

-- Q1: Rank customers by total lifetime value within each branch
-- Skills: DENSE_RANK, SUM aggregate, partition strategy
WITH customer_ltv AS (
    SELECT
        c.customer_id,
        c.first_name || ' ' || c.last_name AS full_name,
        a.branch_id,
        b.branch_name,
        SUM(t.amount)                       AS lifetime_value,
        COUNT(DISTINCT a.account_id)        AS num_accounts,
        COUNT(t.transaction_id)             AS total_transactions,
        MIN(t.transaction_date)             AS first_txn_date,
        MAX(t.transaction_date)             AS last_txn_date
    FROM core.customers c
    JOIN core.accounts a  ON c.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
    JOIN core.branches b  ON a.branch_id = b.branch_id
    WHERE t.transaction_type IN ('deposit','transfer_in','interest_credit')
    GROUP BY c.customer_id, c.first_name, c.last_name, a.branch_id, b.branch_name
)
SELECT
    full_name,
    branch_name,
    lifetime_value,
    num_accounts,
    total_transactions,
    first_txn_date,
    last_txn_date,
    last_txn_date - first_txn_date          AS customer_tenure_days,
    DENSE_RANK() OVER (
        PARTITION BY branch_id
        ORDER BY lifetime_value DESC
    )                                        AS branch_ltv_rank,
    PERCENT_RANK() OVER (
        ORDER BY lifetime_value DESC
    )                                        AS overall_percentile,
    NTILE(10) OVER (
        ORDER BY lifetime_value DESC
    )                                        AS decile
FROM customer_ltv
ORDER BY branch_name, branch_ltv_rank;


-- Q2: Running balance per account with daily net change
-- Skills: SUM OVER (ORDER BY), LAG for delta detection
SELECT
    a.account_id,
    a.account_number,
    t.transaction_date,
    t.transaction_type,
    t.amount,
    SUM(
        CASE
            WHEN t.transaction_type IN ('deposit','transfer_in','interest_credit','refund')
                THEN t.amount
            ELSE -t.amount
        END
    ) OVER (
        PARTITION BY a.account_id
        ORDER BY t.transaction_date, t.transaction_id
        ROWS UNBOUNDED PRECEDING
    )                                                   AS running_balance,
    t.amount - LAG(t.amount) OVER (
        PARTITION BY a.account_id
        ORDER BY t.transaction_date, t.transaction_id
    )                                                   AS amount_delta_from_prev,
    LEAD(t.transaction_date) OVER (
        PARTITION BY a.account_id
        ORDER BY t.transaction_date
    ) - t.transaction_date                              AS days_until_next_txn
FROM core.accounts a
JOIN core.transactions t ON a.account_id = t.account_id
ORDER BY a.account_id, t.transaction_date, t.transaction_id;


-- Q3: 7-day and 30-day moving average of transaction amounts per account
-- Skills: ROWS BETWEEN, AVG window, multiple window definitions
SELECT
    account_id,
    transaction_date,
    amount,
    AVG(amount) OVER w7   AS moving_avg_7d,
    AVG(amount) OVER w30  AS moving_avg_30d,
    SUM(amount) OVER w7   AS moving_sum_7d,
    SUM(amount) OVER w30  AS moving_sum_30d,
    COUNT(*)    OVER w7   AS txn_count_7d,
    STDDEV(amount) OVER w30 AS volatility_30d
FROM core.transactions
WHERE transaction_date >= CURRENT_DATE - INTERVAL '1 year'
WINDOW
    w7  AS (PARTITION BY account_id ORDER BY transaction_date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW),
    w30 AS (PARTITION BY account_id ORDER BY transaction_date ROWS BETWEEN 29 PRECEDING AND CURRENT ROW)
ORDER BY account_id, transaction_date;


-- Q4: First, last, and Nth transaction per customer using ROW_NUMBER
-- Skills: ROW_NUMBER, conditional aggregation, FILTER clause
WITH ranked_txns AS (
    SELECT
        c.customer_id,
        c.first_name || ' ' || c.last_name AS customer_name,
        t.transaction_id,
        t.transaction_date,
        t.amount,
        t.transaction_type,
        ROW_NUMBER() OVER (
            PARTITION BY c.customer_id
            ORDER BY t.transaction_date ASC, t.transaction_id ASC
        ) AS txn_asc_rank,
        ROW_NUMBER() OVER (
            PARTITION BY c.customer_id
            ORDER BY t.transaction_date DESC, t.transaction_id DESC
        ) AS txn_desc_rank,
        COUNT(*) OVER (PARTITION BY c.customer_id) AS total_txns
    FROM core.customers c
    JOIN core.accounts a  ON c.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
)
SELECT
    customer_id,
    customer_name,
    total_txns,
    MAX(CASE WHEN txn_asc_rank  = 1 THEN transaction_date END) AS first_txn_date,
    MAX(CASE WHEN txn_asc_rank  = 1 THEN amount END)           AS first_txn_amount,
    MAX(CASE WHEN txn_asc_rank  = 1 THEN transaction_type END) AS first_txn_type,
    MAX(CASE WHEN txn_desc_rank = 1 THEN transaction_date END) AS last_txn_date,
    MAX(CASE WHEN txn_desc_rank = 1 THEN amount END)           AS last_txn_amount,
    MAX(CASE WHEN txn_asc_rank  = 5 THEN amount END)           AS fifth_txn_amount
FROM ranked_txns
WHERE txn_asc_rank = 1 OR txn_desc_rank = 1 OR txn_asc_rank = 5
GROUP BY customer_id, customer_name, total_txns
ORDER BY total_txns DESC;


-- **************************************************************************
-- SECTION 2: RECURSIVE CTEs — HIERARCHIES AND GRAPH TRAVERSAL
-- **************************************************************************

-- Q5: Organizational hierarchy — full reporting chain from CEO to leaf employees
-- Skills: Recursive CTE, path construction, depth tracking
WITH RECURSIVE org_tree AS (
    -- Anchor: top-level managers (no manager above them)
    SELECT
        e.employee_id,
        e.first_name || ' ' || e.last_name AS employee_name,
        e.position_title,
        e.manager_id,
        e.branch_id,
        1                                    AS depth,
        ARRAY[e.employee_id]                 AS path,
        e.first_name || ' ' || e.last_name   AS chain
    FROM core.employees e
    WHERE e.manager_id IS NULL

    UNION ALL

    -- Recursive: employees who report to someone already in the tree
    SELECT
        e.employee_id,
        e.first_name || ' ' || e.last_name,
        e.position_title,
        e.manager_id,
        e.branch_id,
        ot.depth + 1,
        ot.path || e.employee_id,
        ot.chain || ' > ' || e.first_name || ' ' || e.last_name
    FROM core.employees e
    JOIN org_tree ot ON e.manager_id = ot.employee_id
    WHERE NOT e.employee_id = ANY(ot.path)  -- cycle prevention
)
SELECT
    employee_id,
    REPEAT('  ', depth - 1) || employee_name AS indented_name,
    position_title,
    depth,
    chain                                      AS full_reporting_chain,
    array_length(path, 1)                      AS chain_length,
    (
        SELECT COUNT(*)
        FROM org_tree sub
        WHERE sub.path @> ARRAY[org_tree.employee_id]
          AND sub.employee_id != org_tree.employee_id
    )                                          AS total_reports_below
FROM org_tree
ORDER BY path;


-- Q6: Recursive transaction chain — trace money flow through transfer chains
-- Skills: Recursive CTE on transactions, graph traversal with depth limit
WITH RECURSIVE money_trail AS (
    SELECT
        t.transaction_id,
        t.source_account_id,
        t.account_id        AS dest_account_id,
        t.amount,
        t.transaction_date,
        1                   AS hop,
        ARRAY[t.transaction_id] AS trail,
        t.amount            AS original_amount
    FROM core.transactions t
    WHERE t.transaction_type = 'transfer_out'
      AND t.amount > 10000  -- start from large transfers
      AND t.transaction_date >= CURRENT_DATE - INTERVAL '90 days'

    UNION ALL

    SELECT
        t2.transaction_id,
        t2.source_account_id,
        t2.account_id,
        t2.amount,
        t2.transaction_date,
        mt.hop + 1,
        mt.trail || t2.transaction_id,
        mt.original_amount
    FROM core.transactions t2
    JOIN money_trail mt ON t2.source_account_id = mt.dest_account_id
    WHERE t2.transaction_type = 'transfer_out'
      AND t2.transaction_date BETWEEN mt.transaction_date AND mt.transaction_date + INTERVAL '7 days'
      AND NOT t2.transaction_id = ANY(mt.trail)  -- prevent cycles
      AND mt.hop < 10                             -- depth limit
)
SELECT
    original_amount,
    hop,
    source_account_id,
    dest_account_id,
    amount,
    transaction_date,
    trail,
    ROUND((amount::numeric / original_amount) * 100, 2) AS pct_of_original
FROM money_trail
WHERE hop > 1  -- only show chains, not starting nodes
ORDER BY original_amount DESC, trail;


-- **************************************************************************
-- SECTION 3: RFM CUSTOMER SEGMENTATION
-- **************************************************************************

-- Q7: Full RFM (Recency, Frequency, Monetary) segmentation with business labels
-- Skills: NTILE, CASE expressions, multi-level aggregation
WITH rfm_raw AS (
    SELECT
        c.customer_id,
        c.first_name || ' ' || c.last_name    AS customer_name,
        c.email,
        CURRENT_DATE - MAX(t.transaction_date) AS recency_days,
        COUNT(DISTINCT t.transaction_id)       AS frequency,
        SUM(t.amount)                          AS monetary,
        AVG(t.amount)                          AS avg_txn_value,
        COUNT(DISTINCT a.account_id)           AS num_accounts
    FROM core.customers c
    JOIN core.accounts a     ON c.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
    WHERE t.transaction_date >= CURRENT_DATE - INTERVAL '2 years'
    GROUP BY c.customer_id, c.first_name, c.last_name, c.email
),
rfm_scored AS (
    SELECT
        *,
        NTILE(5) OVER (ORDER BY recency_days ASC)  AS r_score,  -- lower recency = better
        NTILE(5) OVER (ORDER BY frequency DESC)     AS f_score,
        NTILE(5) OVER (ORDER BY monetary DESC)      AS m_score
    FROM rfm_raw
),
rfm_labeled AS (
    SELECT
        *,
        r_score * 100 + f_score * 10 + m_score AS rfm_combined,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 AND m_score >= 4 THEN 'Champions'
            WHEN r_score >= 4 AND f_score >= 3                  THEN 'Loyal Customers'
            WHEN r_score >= 4 AND f_score <= 2                  THEN 'New Customers'
            WHEN r_score >= 3 AND f_score >= 3 AND m_score >= 3 THEN 'Potential Loyalists'
            WHEN r_score >= 3 AND m_score >= 4                  THEN 'Big Spenders'
            WHEN r_score <= 2 AND f_score >= 3                  THEN 'At Risk'
            WHEN r_score <= 2 AND f_score >= 4 AND m_score >= 4 THEN 'Cant Lose Them'
            WHEN r_score <= 2 AND f_score <= 2                  THEN 'Lost'
            WHEN r_score = 3 AND f_score = 3                    THEN 'Need Attention'
            ELSE 'Others'
        END AS customer_segment
    FROM rfm_scored
)
SELECT
    customer_segment,
    COUNT(*)                                  AS num_customers,
    ROUND(AVG(recency_days), 1)               AS avg_recency,
    ROUND(AVG(frequency), 1)                  AS avg_frequency,
    ROUND(AVG(monetary), 2)                   AS avg_monetary,
    ROUND(AVG(avg_txn_value), 2)              AS avg_txn_value,
    ROUND(SUM(monetary), 2)                   AS segment_total_value,
    ROUND(
        SUM(monetary) * 100.0 / SUM(SUM(monetary)) OVER (),
        2
    )                                         AS pct_of_total_revenue
FROM rfm_labeled
GROUP BY customer_segment
ORDER BY avg_monetary DESC;


-- **************************************************************************
-- SECTION 4: COHORT ANALYSIS — RETENTION AND CHURN
-- **************************************************************************

-- Q8: Monthly cohort retention analysis
-- Skills: DATE_TRUNC, self-join, cohort matrix generation
WITH customer_first_txn AS (
    SELECT
        c.customer_id,
        DATE_TRUNC('month', MIN(t.transaction_date))::DATE AS cohort_month
    FROM core.customers c
    JOIN core.accounts a     ON c.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
    GROUP BY c.customer_id
),
cohort_activity AS (
    SELECT
        cft.customer_id,
        cft.cohort_month,
        DATE_TRUNC('month', t.transaction_date)::DATE AS activity_month,
        (
            EXTRACT(YEAR FROM DATE_TRUNC('month', t.transaction_date)) * 12
            + EXTRACT(MONTH FROM DATE_TRUNC('month', t.transaction_date))
            - EXTRACT(YEAR FROM cft.cohort_month) * 12
            - EXTRACT(MONTH FROM cft.cohort_month)
        )::INT AS month_offset
    FROM customer_first_txn cft
    JOIN core.accounts a     ON cft.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
),
cohort_sizes AS (
    SELECT cohort_month, COUNT(DISTINCT customer_id) AS cohort_size
    FROM customer_first_txn
    GROUP BY cohort_month
),
retention AS (
    SELECT
        ca.cohort_month,
        ca.month_offset,
        COUNT(DISTINCT ca.customer_id) AS active_customers
    FROM cohort_activity ca
    GROUP BY ca.cohort_month, ca.month_offset
)
SELECT
    r.cohort_month,
    cs.cohort_size,
    r.month_offset,
    r.active_customers,
    ROUND(
        r.active_customers * 100.0 / cs.cohort_size,
        2
    ) AS retention_pct,
    cs.cohort_size - r.active_customers AS churned_count
FROM retention r
JOIN cohort_sizes cs ON r.cohort_month = cs.cohort_month
WHERE r.month_offset BETWEEN 0 AND 12
ORDER BY r.cohort_month, r.month_offset;


-- Q9: Churn prediction feature set — customers likely to churn
-- Skills: Multiple window functions, feature engineering
WITH customer_metrics AS (
    SELECT
        c.customer_id,
        COUNT(t.transaction_id)                                   AS total_txns,
        SUM(t.amount)                                             AS total_amount,
        AVG(t.amount)                                             AS avg_amount,
        STDDEV(t.amount)                                          AS stddev_amount,
        MAX(t.transaction_date)                                   AS last_txn_date,
        CURRENT_DATE - MAX(t.transaction_date)                    AS days_since_last_txn,
        COUNT(DISTINCT DATE_TRUNC('month', t.transaction_date))   AS active_months,
        COUNT(DISTINCT DATE_TRUNC('week', t.transaction_date))    AS active_weeks,
        -- Trend: compare last 90 days vs prior 90 days
        COUNT(*) FILTER (
            WHERE t.transaction_date >= CURRENT_DATE - 90
        )                                                         AS txns_last_90d,
        COUNT(*) FILTER (
            WHERE t.transaction_date BETWEEN CURRENT_DATE - 180 AND CURRENT_DATE - 91
        )                                                         AS txns_prev_90d,
        SUM(t.amount) FILTER (
            WHERE t.transaction_date >= CURRENT_DATE - 90
        )                                                         AS amount_last_90d,
        SUM(t.amount) FILTER (
            WHERE t.transaction_date BETWEEN CURRENT_DATE - 180 AND CURRENT_DATE - 91
        )                                                         AS amount_prev_90d
    FROM core.customers c
    JOIN core.accounts a     ON c.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
    GROUP BY c.customer_id
)
SELECT
    customer_id,
    total_txns,
    total_amount,
    avg_amount,
    days_since_last_txn,
    active_months,
    -- Engagement velocity
    ROUND(total_txns::numeric / GREATEST(active_months, 1), 2)   AS txns_per_active_month,
    -- Activity trend (negative = declining)
    txns_last_90d - txns_prev_90d                                 AS txn_count_trend,
    CASE
        WHEN txns_prev_90d > 0
        THEN ROUND((txns_last_90d - txns_prev_90d) * 100.0 / txns_prev_90d, 2)
        ELSE NULL
    END                                                           AS txn_trend_pct,
    -- Amount trend
    COALESCE(amount_last_90d, 0) - COALESCE(amount_prev_90d, 0)  AS amount_trend,
    -- Coefficient of variation (consistency)
    CASE
        WHEN avg_amount > 0
        THEN ROUND(stddev_amount / avg_amount, 4)
        ELSE NULL
    END                                                           AS coeff_of_variation,
    -- Churn risk score (heuristic)
    CASE
        WHEN days_since_last_txn > 180 THEN 'HIGH'
        WHEN days_since_last_txn > 90 OR txns_last_90d < txns_prev_90d * 0.3 THEN 'MEDIUM'
        WHEN txns_last_90d < txns_prev_90d * 0.7 THEN 'LOW'
        ELSE 'MINIMAL'
    END                                                           AS churn_risk
FROM customer_metrics
ORDER BY days_since_last_txn DESC;


-- **************************************************************************
-- SECTION 5: FRAUD DETECTION PATTERNS
-- **************************************************************************

-- Q10: Velocity-based fraud detection — too many transactions in short windows
-- Skills: Window functions with RANGE, COUNT OVER time-based frames
SELECT
    t.transaction_id,
    t.account_id,
    t.amount,
    t.transaction_date,
    t.transaction_type,
    COUNT(*) OVER (
        PARTITION BY t.account_id
        ORDER BY t.transaction_date
        RANGE BETWEEN INTERVAL '1 hour' PRECEDING AND CURRENT ROW
    )                                              AS txns_in_last_hour,
    SUM(t.amount) OVER (
        PARTITION BY t.account_id
        ORDER BY t.transaction_date
        RANGE BETWEEN INTERVAL '1 hour' PRECEDING AND CURRENT ROW
    )                                              AS total_in_last_hour,
    COUNT(*) OVER (
        PARTITION BY t.account_id
        ORDER BY t.transaction_date
        RANGE BETWEEN INTERVAL '24 hours' PRECEDING AND CURRENT ROW
    )                                              AS txns_in_last_24h,
    SUM(t.amount) OVER (
        PARTITION BY t.account_id
        ORDER BY t.transaction_date
        RANGE BETWEEN INTERVAL '24 hours' PRECEDING AND CURRENT ROW
    )                                              AS total_in_last_24h
FROM core.transactions t
WHERE t.transaction_date >= CURRENT_DATE - INTERVAL '30 days'
QUALIFY
    -- Flag: >5 txns in 1 hour OR >$50K in 24 hours
    COUNT(*) OVER (
        PARTITION BY t.account_id
        ORDER BY t.transaction_date
        RANGE BETWEEN INTERVAL '1 hour' PRECEDING AND CURRENT ROW
    ) > 5
    OR
    SUM(t.amount) OVER (
        PARTITION BY t.account_id
        ORDER BY t.transaction_date
        RANGE BETWEEN INTERVAL '24 hours' PRECEDING AND CURRENT ROW
    ) > 50000
ORDER BY total_in_last_24h DESC;


-- Q11: Structuring detection — amounts just below reporting thresholds
-- Skills: Statistical analysis, pattern detection, FILTER clause
WITH threshold_analysis AS (
    SELECT
        t.account_id,
        t.transaction_date::DATE AS txn_date,
        COUNT(*) FILTER (WHERE t.amount BETWEEN 9000 AND 9999)   AS near_10k_count,
        COUNT(*) FILTER (WHERE t.amount BETWEEN 4500 AND 4999)   AS near_5k_count,
        SUM(t.amount) FILTER (WHERE t.amount BETWEEN 9000 AND 9999) AS near_10k_total,
        COUNT(*)                                                  AS daily_txn_count,
        SUM(t.amount)                                             AS daily_total
    FROM core.transactions t
    WHERE t.transaction_type IN ('deposit','withdrawal','transfer_out')
    GROUP BY t.account_id, t.transaction_date::DATE
)
SELECT
    ta.account_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    ta.txn_date,
    ta.near_10k_count,
    ta.near_10k_total,
    ta.daily_txn_count,
    ta.daily_total,
    -- Suspicious if multiple near-threshold deposits in a day
    CASE
        WHEN ta.near_10k_count >= 2 AND ta.near_10k_total > 18000 THEN 'HIGH - Likely Structuring'
        WHEN ta.near_10k_count >= 1 AND ta.daily_total > 25000    THEN 'MEDIUM - Pattern Watch'
        WHEN ta.near_5k_count >= 3                                 THEN 'MEDIUM - Sub-5K Structuring'
        ELSE 'LOW'
    END AS structuring_risk
FROM threshold_analysis ta
JOIN core.accounts a  ON ta.account_id = a.account_id
JOIN core.customers c ON a.customer_id = c.customer_id
WHERE ta.near_10k_count >= 1 OR ta.near_5k_count >= 2
ORDER BY ta.near_10k_count DESC, ta.daily_total DESC;


-- Q12: Round-trip (layering) detection — money cycling between accounts
-- Skills: Self-join on transactions, temporal proximity matching
WITH outgoing AS (
    SELECT
        t.transaction_id   AS out_txn_id,
        t.account_id       AS source_account,
        t.source_account_id AS via_account,
        t.amount           AS out_amount,
        t.transaction_date AS out_date
    FROM core.transactions t
    WHERE t.transaction_type = 'transfer_out'
      AND t.amount > 5000
      AND t.transaction_date >= CURRENT_DATE - INTERVAL '90 days'
),
incoming AS (
    SELECT
        t.transaction_id   AS in_txn_id,
        t.account_id       AS dest_account,
        t.amount           AS in_amount,
        t.transaction_date AS in_date
    FROM core.transactions t
    WHERE t.transaction_type = 'transfer_in'
      AND t.amount > 5000
      AND t.transaction_date >= CURRENT_DATE - INTERVAL '90 days'
)
SELECT
    o.source_account,
    o.out_amount,
    o.out_date,
    i.dest_account,
    i.in_amount,
    i.in_date,
    ABS(o.out_amount - i.in_amount)                              AS amount_diff,
    ROUND(ABS(o.out_amount - i.in_amount) * 100.0 / o.out_amount, 2) AS diff_pct,
    i.in_date - o.out_date                                       AS days_apart,
    CASE
        WHEN ABS(o.out_amount - i.in_amount) / o.out_amount < 0.02
         AND i.in_date - o.out_date BETWEEN INTERVAL '0 days' AND INTERVAL '3 days'
        THEN 'HIGH - Probable Round-Trip'
        WHEN ABS(o.out_amount - i.in_amount) / o.out_amount < 0.05
         AND i.in_date - o.out_date BETWEEN INTERVAL '0 days' AND INTERVAL '7 days'
        THEN 'MEDIUM - Possible Layering'
        ELSE 'LOW'
    END AS round_trip_risk
FROM outgoing o
JOIN incoming i
    ON  i.dest_account = o.source_account         -- money comes back to source
    AND i.in_date >= o.out_date                    -- incoming after outgoing
    AND i.in_date <= o.out_date + INTERVAL '7 days'
    AND ABS(o.out_amount - i.in_amount) / o.out_amount < 0.05  -- within 5%
ORDER BY round_trip_risk, o.out_amount DESC;


-- **************************************************************************
-- SECTION 6: TIME-SERIES ANALYSIS AND YoY/MoM TRENDS
-- **************************************************************************

-- Q13: Year-over-Year and Month-over-Month revenue comparison
-- Skills: DATE_TRUNC, LAG across partitions, growth rate calculations
WITH monthly_revenue AS (
    SELECT
        DATE_TRUNC('month', t.transaction_date)::DATE  AS revenue_month,
        EXTRACT(YEAR FROM t.transaction_date)           AS yr,
        EXTRACT(MONTH FROM t.transaction_date)          AS mo,
        SUM(t.amount) FILTER (WHERE t.transaction_type IN ('deposit','transfer_in','interest_credit'))
                                                        AS gross_inflow,
        SUM(t.amount) FILTER (WHERE t.transaction_type IN ('withdrawal','transfer_out','fee'))
                                                        AS gross_outflow,
        COUNT(DISTINCT t.account_id)                    AS active_accounts,
        COUNT(t.transaction_id)                         AS txn_volume
    FROM core.transactions t
    GROUP BY 1, 2, 3
)
SELECT
    revenue_month,
    gross_inflow,
    gross_outflow,
    gross_inflow - gross_outflow                        AS net_revenue,
    txn_volume,
    active_accounts,
    -- MoM comparison
    LAG(gross_inflow) OVER (ORDER BY revenue_month)     AS prev_month_inflow,
    ROUND(
        (gross_inflow - LAG(gross_inflow) OVER (ORDER BY revenue_month))
        * 100.0 / NULLIF(LAG(gross_inflow) OVER (ORDER BY revenue_month), 0),
        2
    )                                                   AS mom_inflow_growth_pct,
    -- YoY comparison (same month, prior year)
    LAG(gross_inflow, 12) OVER (ORDER BY revenue_month) AS same_month_prior_year,
    ROUND(
        (gross_inflow - LAG(gross_inflow, 12) OVER (ORDER BY revenue_month))
        * 100.0 / NULLIF(LAG(gross_inflow, 12) OVER (ORDER BY revenue_month), 0),
        2
    )                                                   AS yoy_inflow_growth_pct,
    -- Rolling 3-month average
    ROUND(AVG(gross_inflow) OVER (
        ORDER BY revenue_month
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ), 2)                                               AS rolling_3m_avg_inflow
FROM monthly_revenue
ORDER BY revenue_month;


-- Q14: Cumulative revenue with target tracking
-- Skills: SUM OVER, CASE for target comparison, cumulative %
WITH daily_rev AS (
    SELECT
        t.transaction_date::DATE AS rev_date,
        EXTRACT(MONTH FROM t.transaction_date) AS mo,
        EXTRACT(YEAR FROM t.transaction_date) AS yr,
        SUM(t.amount) AS daily_revenue
    FROM core.transactions t
    WHERE t.transaction_type IN ('deposit','transfer_in','interest_credit')
      AND t.transaction_date >= DATE_TRUNC('year', CURRENT_DATE)
    GROUP BY 1, 2, 3
)
SELECT
    rev_date,
    daily_revenue,
    SUM(daily_revenue) OVER (
        PARTITION BY yr, mo
        ORDER BY rev_date
    )                                              AS mtd_cumulative,
    SUM(daily_revenue) OVER (
        PARTITION BY yr
        ORDER BY rev_date
    )                                              AS ytd_cumulative,
    -- Assume monthly target = $5M
    ROUND(
        SUM(daily_revenue) OVER (
            PARTITION BY yr, mo ORDER BY rev_date
        ) * 100.0 / 5000000,
        2
    )                                              AS pct_of_monthly_target,
    -- Days remaining in month
    (DATE_TRUNC('month', rev_date) + INTERVAL '1 month - 1 day')::DATE - rev_date AS days_remaining,
    -- Required daily run rate to hit target
    ROUND(
        (5000000 - SUM(daily_revenue) OVER (PARTITION BY yr, mo ORDER BY rev_date))
        / GREATEST(
            EXTRACT(DAY FROM (DATE_TRUNC('month', rev_date) + INTERVAL '1 month - 1 day')::DATE - rev_date + 1)::INT,
            1
        ),
        2
    )                                              AS required_daily_rate
FROM daily_rev
ORDER BY rev_date;


-- **************************************************************************
-- SECTION 7: GROUPING SETS, CUBE, AND ROLLUP
-- **************************************************************************

-- Q15: Multi-dimensional revenue summary with GROUPING SETS
-- Skills: GROUPING SETS, GROUPING() function, conditional formatting
SELECT
    COALESCE(b.branch_name, '** ALL BRANCHES **')       AS branch,
    COALESCE(t.transaction_type::TEXT, '** ALL TYPES **') AS txn_type,
    COALESCE(
        TO_CHAR(DATE_TRUNC('quarter', t.transaction_date), 'YYYY-"Q"Q'),
        '** ALL QUARTERS **'
    )                                                    AS quarter,
    COUNT(*)                                             AS txn_count,
    SUM(t.amount)                                        AS total_amount,
    AVG(t.amount)                                        AS avg_amount,
    GROUPING(b.branch_name, t.transaction_type,
             DATE_TRUNC('quarter', t.transaction_date))  AS grouping_level
FROM core.transactions t
JOIN core.accounts a ON t.account_id = a.account_id
JOIN core.branches b ON a.branch_id = b.branch_id
WHERE t.transaction_date >= CURRENT_DATE - INTERVAL '2 years'
GROUP BY GROUPING SETS (
    (b.branch_name, t.transaction_type, DATE_TRUNC('quarter', t.transaction_date)),  -- detail
    (b.branch_name, t.transaction_type),                                              -- by branch+type
    (b.branch_name),                                                                  -- by branch
    (t.transaction_type),                                                             -- by type
    ()                                                                                -- grand total
)
ORDER BY
    grouping_level,
    branch,
    txn_type,
    quarter;


-- Q16: CUBE analysis — all possible dimension combinations for loan portfolio
-- Skills: CUBE, cross-tabulation
SELECT
    COALESCE(l.loan_type::TEXT, '-- ALL --')            AS loan_type,
    COALESCE(l.loan_status::TEXT, '-- ALL --')          AS status,
    COALESCE(
        CASE
            WHEN l.interest_rate < 3  THEN 'Low (<3%)'
            WHEN l.interest_rate < 6  THEN 'Mid (3-6%)'
            WHEN l.interest_rate < 10 THEN 'High (6-10%)'
            ELSE 'Very High (>10%)'
        END,
        '-- ALL --'
    )                                                   AS rate_band,
    COUNT(*)                                            AS loan_count,
    SUM(l.principal_amount)                             AS total_principal,
    SUM(l.remaining_balance)                            AS total_outstanding,
    ROUND(AVG(l.interest_rate), 3)                      AS avg_rate,
    ROUND(
        SUM(l.remaining_balance) * 100.0 / NULLIF(SUM(l.principal_amount), 0),
        2
    )                                                   AS outstanding_pct
FROM core.loans l
GROUP BY CUBE (
    l.loan_type,
    l.loan_status,
    CASE
        WHEN l.interest_rate < 3  THEN 'Low (<3%)'
        WHEN l.interest_rate < 6  THEN 'Mid (3-6%)'
        WHEN l.interest_rate < 10 THEN 'High (6-10%)'
        ELSE 'Very High (>10%)'
    END
)
HAVING COUNT(*) > 0
ORDER BY loan_type, status, rate_band;


-- **************************************************************************
-- SECTION 8: LATERAL JOINS AND CORRELATED SUBQUERIES
-- **************************************************************************

-- Q17: Top-3 transactions per account using LATERAL join
-- Skills: LATERAL, LIMIT in subquery, efficient top-N-per-group
SELECT
    a.account_id,
    a.account_number,
    c.first_name || ' ' || c.last_name AS customer_name,
    top3.transaction_id,
    top3.amount,
    top3.transaction_date,
    top3.transaction_type,
    top3.rank_num
FROM core.accounts a
JOIN core.customers c ON a.customer_id = c.customer_id
CROSS JOIN LATERAL (
    SELECT
        t.transaction_id,
        t.amount,
        t.transaction_date,
        t.transaction_type,
        ROW_NUMBER() OVER (ORDER BY t.amount DESC) AS rank_num
    FROM core.transactions t
    WHERE t.account_id = a.account_id
    ORDER BY t.amount DESC
    LIMIT 3
) top3
ORDER BY a.account_id, top3.rank_num;


-- Q18: For each branch, find the customer with the longest inactive streak
-- Skills: LATERAL, gap analysis, MAX absence detection
SELECT
    b.branch_id,
    b.branch_name,
    inactive.customer_id,
    inactive.customer_name,
    inactive.last_txn_date,
    inactive.days_inactive,
    inactive.total_balance
FROM core.branches b
CROSS JOIN LATERAL (
    SELECT
        c.customer_id,
        c.first_name || ' ' || c.last_name AS customer_name,
        MAX(t.transaction_date)::DATE       AS last_txn_date,
        CURRENT_DATE - MAX(t.transaction_date)::DATE AS days_inactive,
        SUM(a.current_balance)              AS total_balance
    FROM core.customers c
    JOIN core.accounts a     ON c.customer_id = a.customer_id AND a.branch_id = b.branch_id
    JOIN core.transactions t ON a.account_id = t.account_id
    GROUP BY c.customer_id, c.first_name, c.last_name
    ORDER BY days_inactive DESC
    LIMIT 1
) inactive
ORDER BY inactive.days_inactive DESC;


-- **************************************************************************
-- SECTION 9: GAP AND ISLAND ANALYSIS
-- **************************************************************************

-- Q19: Identify consecutive days with transactions (islands) and gaps
-- Skills: Gap-and-island technique, ROW_NUMBER difference method
WITH daily_activity AS (
    SELECT DISTINCT
        account_id,
        transaction_date::DATE AS txn_date
    FROM core.transactions
),
islands AS (
    SELECT
        account_id,
        txn_date,
        txn_date - (ROW_NUMBER() OVER (
            PARTITION BY account_id ORDER BY txn_date
        ))::INT AS island_group
    FROM daily_activity
)
SELECT
    account_id,
    MIN(txn_date)                                AS streak_start,
    MAX(txn_date)                                AS streak_end,
    MAX(txn_date) - MIN(txn_date) + 1            AS streak_days,
    COUNT(*)                                     AS active_days_in_streak,
    CASE
        WHEN MAX(txn_date) - MIN(txn_date) + 1 >= 30 THEN 'Power User'
        WHEN MAX(txn_date) - MIN(txn_date) + 1 >= 14 THEN 'Active'
        WHEN MAX(txn_date) - MIN(txn_date) + 1 >= 7  THEN 'Regular'
        ELSE 'Sporadic'
    END                                          AS engagement_tier
FROM islands
GROUP BY account_id, island_group
HAVING MAX(txn_date) - MIN(txn_date) + 1 >= 3  -- at least 3-day streaks
ORDER BY streak_days DESC, account_id;


-- Q20: Identify gaps between transactions exceeding account-specific thresholds
-- Skills: LAG, gap detection, percentile-based thresholds
WITH txn_gaps AS (
    SELECT
        account_id,
        transaction_date,
        LAG(transaction_date) OVER (
            PARTITION BY account_id ORDER BY transaction_date
        )                                            AS prev_txn_date,
        transaction_date - LAG(transaction_date) OVER (
            PARTITION BY account_id ORDER BY transaction_date
        )                                            AS gap_days
    FROM core.transactions
),
account_norms AS (
    SELECT
        account_id,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY gap_days)  AS median_gap,
        PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY gap_days) AS p95_gap,
        AVG(gap_days)                                           AS avg_gap
    FROM txn_gaps
    WHERE gap_days IS NOT NULL
    GROUP BY account_id
)
SELECT
    tg.account_id,
    tg.prev_txn_date,
    tg.transaction_date,
    EXTRACT(DAY FROM tg.gap_days)::INT             AS gap_days,
    ROUND(an.median_gap::numeric, 1)               AS median_gap_days,
    ROUND(an.p95_gap::numeric, 1)                  AS p95_gap_days,
    ROUND(
        EXTRACT(DAY FROM tg.gap_days)::numeric / NULLIF(EXTRACT(DAY FROM an.median_gap), 0),
        2
    )                                              AS gap_vs_median_ratio,
    CASE
        WHEN tg.gap_days > an.p95_gap * 2 THEN 'ANOMALOUS'
        WHEN tg.gap_days > an.p95_gap     THEN 'UNUSUAL'
        ELSE 'NORMAL'
    END                                            AS gap_classification
FROM txn_gaps tg
JOIN account_norms an ON tg.account_id = an.account_id
WHERE tg.gap_days > an.p95_gap  -- only show unusual gaps
ORDER BY gap_days DESC;


-- **************************************************************************
-- SECTION 10: PIVOT TABLES AND CROSS-TABULATION
-- **************************************************************************

-- Q21: Monthly transaction pivot by type (dynamic crosstab)
-- Skills: FILTER clause pivot, conditional aggregation
SELECT
    TO_CHAR(DATE_TRUNC('month', t.transaction_date), 'YYYY-MM') AS month,
    COUNT(*) FILTER (WHERE t.transaction_type = 'deposit')       AS deposits_count,
    SUM(t.amount) FILTER (WHERE t.transaction_type = 'deposit')  AS deposits_amount,
    COUNT(*) FILTER (WHERE t.transaction_type = 'withdrawal')    AS withdrawals_count,
    SUM(t.amount) FILTER (WHERE t.transaction_type = 'withdrawal') AS withdrawals_amount,
    COUNT(*) FILTER (WHERE t.transaction_type = 'transfer_out')  AS transfers_out_count,
    SUM(t.amount) FILTER (WHERE t.transaction_type = 'transfer_out') AS transfers_out_amount,
    COUNT(*) FILTER (WHERE t.transaction_type = 'transfer_in')   AS transfers_in_count,
    SUM(t.amount) FILTER (WHERE t.transaction_type = 'transfer_in') AS transfers_in_amount,
    COUNT(*) FILTER (WHERE t.transaction_type = 'fee')           AS fees_count,
    SUM(t.amount) FILTER (WHERE t.transaction_type = 'fee')      AS fees_amount,
    -- Net flow
    COALESCE(SUM(t.amount) FILTER (WHERE t.transaction_type IN ('deposit','transfer_in','interest_credit')), 0)
    - COALESCE(SUM(t.amount) FILTER (WHERE t.transaction_type IN ('withdrawal','transfer_out','fee')), 0)
                                                                  AS net_flow
FROM core.transactions t
WHERE t.transaction_date >= CURRENT_DATE - INTERVAL '2 years'
GROUP BY 1
ORDER BY 1;


-- Q22: Branch performance scorecard — pivoted KPIs
-- Skills: Multi-metric pivot, ranking within each KPI
WITH branch_kpis AS (
    SELECT
        b.branch_id,
        b.branch_name,
        b.city,
        b.state,
        COUNT(DISTINCT a.customer_id)                   AS total_customers,
        COUNT(DISTINCT a.account_id)                    AS total_accounts,
        SUM(a.current_balance)                          AS total_aum,
        COUNT(t.transaction_id)                         AS total_txns,
        SUM(t.amount)                                   AS total_volume,
        COUNT(DISTINCT l.loan_id)                       AS active_loans,
        SUM(l.remaining_balance)                        AS loan_exposure,
        COUNT(*) FILTER (WHERE l.loan_status = 'defaulted') AS defaulted_loans
    FROM core.branches b
    LEFT JOIN core.accounts a    ON b.branch_id = a.branch_id
    LEFT JOIN core.transactions t ON a.account_id = t.account_id
                                  AND t.transaction_date >= CURRENT_DATE - INTERVAL '1 year'
    LEFT JOIN core.loans l       ON a.account_id = l.account_id
    GROUP BY b.branch_id, b.branch_name, b.city, b.state
)
SELECT
    branch_name,
    city || ', ' || state                                       AS location,
    total_customers,
    RANK() OVER (ORDER BY total_customers DESC)                 AS customer_rank,
    total_aum,
    RANK() OVER (ORDER BY total_aum DESC)                       AS aum_rank,
    total_volume,
    RANK() OVER (ORDER BY total_volume DESC)                    AS volume_rank,
    active_loans,
    ROUND(
        defaulted_loans * 100.0 / NULLIF(active_loans, 0), 2
    )                                                           AS default_rate_pct,
    RANK() OVER (
        ORDER BY defaulted_loans * 1.0 / NULLIF(active_loans, 0) ASC
    )                                                           AS credit_quality_rank,
    -- Composite score (lower is better)
    RANK() OVER (ORDER BY total_customers DESC)
    + RANK() OVER (ORDER BY total_aum DESC)
    + RANK() OVER (ORDER BY total_volume DESC)
    + RANK() OVER (ORDER BY defaulted_loans * 1.0 / NULLIF(active_loans, 0) ASC)
                                                                AS composite_rank_score
FROM branch_kpis
ORDER BY composite_rank_score;


-- **************************************************************************
-- SECTION 11: ADVANCED WINDOW PATTERNS
-- **************************************************************************

-- Q23: Detect account balance anomalies using Z-score within rolling window
-- Skills: STDDEV OVER, statistical anomaly detection, QUALIFY
WITH daily_balances AS (
    SELECT
        a.account_id,
        t.transaction_date::DATE AS bal_date,
        SUM(
            CASE
                WHEN t.transaction_type IN ('deposit','transfer_in','interest_credit','refund')
                    THEN t.amount
                ELSE -t.amount
            END
        ) AS daily_net_change
    FROM core.accounts a
    JOIN core.transactions t ON a.account_id = t.account_id
    GROUP BY a.account_id, t.transaction_date::DATE
)
SELECT
    account_id,
    bal_date,
    daily_net_change,
    AVG(daily_net_change) OVER w30                              AS mean_30d,
    STDDEV(daily_net_change) OVER w30                           AS stddev_30d,
    CASE
        WHEN STDDEV(daily_net_change) OVER w30 > 0
        THEN ROUND(
            (daily_net_change - AVG(daily_net_change) OVER w30)
            / STDDEV(daily_net_change) OVER w30,
            3
        )
        ELSE 0
    END                                                         AS z_score,
    CASE
        WHEN ABS(
            (daily_net_change - AVG(daily_net_change) OVER w30)
            / NULLIF(STDDEV(daily_net_change) OVER w30, 0)
        ) > 3 THEN 'EXTREME ANOMALY'
        WHEN ABS(
            (daily_net_change - AVG(daily_net_change) OVER w30)
            / NULLIF(STDDEV(daily_net_change) OVER w30, 0)
        ) > 2 THEN 'ANOMALY'
        ELSE 'NORMAL'
    END                                                         AS anomaly_flag
FROM daily_balances
WINDOW w30 AS (
    PARTITION BY account_id
    ORDER BY bal_date
    ROWS BETWEEN 29 PRECEDING AND CURRENT ROW
)
ORDER BY ABS(
    (daily_net_change - AVG(daily_net_change) OVER w30)
    / NULLIF(STDDEV(daily_net_change) OVER w30, 0)
) DESC NULLS LAST;


-- Q24: Sessionization — group transactions into "sessions" with 30-min inactivity gap
-- Skills: LAG for gap detection, SUM for session ID generation
WITH txn_with_gap AS (
    SELECT
        account_id,
        transaction_id,
        transaction_date,
        amount,
        transaction_type,
        LAG(transaction_date) OVER (
            PARTITION BY account_id ORDER BY transaction_date
        ) AS prev_txn_time,
        CASE
            WHEN transaction_date - LAG(transaction_date) OVER (
                PARTITION BY account_id ORDER BY transaction_date
            ) > INTERVAL '30 minutes'
            OR LAG(transaction_date) OVER (
                PARTITION BY account_id ORDER BY transaction_date
            ) IS NULL
            THEN 1
            ELSE 0
        END AS new_session_flag
    FROM core.transactions
),
sessionized AS (
    SELECT
        *,
        SUM(new_session_flag) OVER (
            PARTITION BY account_id
            ORDER BY transaction_date
        ) AS session_id
    FROM txn_with_gap
)
SELECT
    account_id,
    session_id,
    MIN(transaction_date)                       AS session_start,
    MAX(transaction_date)                       AS session_end,
    MAX(transaction_date) - MIN(transaction_date) AS session_duration,
    COUNT(*)                                    AS txns_in_session,
    SUM(amount)                                 AS session_total,
    ARRAY_AGG(transaction_type ORDER BY transaction_date) AS txn_sequence,
    ARRAY_AGG(amount ORDER BY transaction_date) AS amount_sequence
FROM sessionized
GROUP BY account_id, session_id
HAVING COUNT(*) > 1  -- sessions with multiple transactions
ORDER BY session_total DESC;


-- **************************************************************************
-- SECTION 12: LOAN ANALYTICS AND FINANCIAL CALCULATIONS
-- **************************************************************************

-- Q25: Loan amortization schedule generator
-- Skills: GENERATE_SERIES, financial math, recursive calculation
WITH loan_params AS (
    SELECT
        l.loan_id,
        l.account_id,
        l.principal_amount,
        l.interest_rate / 100.0 / 12          AS monthly_rate,
        l.term_months,
        -- PMT formula: M = P * [r(1+r)^n] / [(1+r)^n - 1]
        l.principal_amount
        * (l.interest_rate / 100.0 / 12 * POWER(1 + l.interest_rate / 100.0 / 12, l.term_months))
        / (POWER(1 + l.interest_rate / 100.0 / 12, l.term_months) - 1)
                                               AS monthly_payment,
        l.start_date
    FROM core.loans l
    WHERE l.loan_status = 'active'
    LIMIT 10  -- demonstrate for first 10 loans
),
schedule AS (
    SELECT
        lp.loan_id,
        gs.n                                                     AS payment_number,
        lp.start_date + (gs.n || ' months')::INTERVAL            AS payment_date,
        lp.monthly_payment                                       AS payment_amount,
        -- Interest portion decreases over time
        lp.principal_amount
        * lp.monthly_rate
        * POWER(1 + lp.monthly_rate, gs.n - 1)
        / (POWER(1 + lp.monthly_rate, lp.term_months) - 1)
        * (POWER(1 + lp.monthly_rate, lp.term_months) - POWER(1 + lp.monthly_rate, gs.n - 1))
        / POWER(1 + lp.monthly_rate, gs.n - 1)
                                                                  AS interest_portion_approx,
        -- Remaining balance
        lp.principal_amount
        * (POWER(1 + lp.monthly_rate, lp.term_months) - POWER(1 + lp.monthly_rate, gs.n))
        / (POWER(1 + lp.monthly_rate, lp.term_months) - 1)
                                                                  AS remaining_balance
    FROM loan_params lp
    CROSS JOIN GENERATE_SERIES(1, lp.term_months) AS gs(n)
)
SELECT
    loan_id,
    payment_number,
    payment_date::DATE,
    ROUND(payment_amount, 2)                                     AS payment,
    ROUND(payment_amount - (remaining_balance * monthly_rate), 2) AS principal_paid,
    ROUND(remaining_balance, 2)                                  AS balance_after,
    ROUND(
        (1 - remaining_balance / first_value(remaining_balance) OVER (
            PARTITION BY loan_id ORDER BY payment_number
        )) * 100, 2
    )                                                            AS pct_paid_off
FROM schedule s
JOIN loan_params lp USING (loan_id)
CROSS JOIN LATERAL (
    SELECT lp.monthly_rate
) rates(monthly_rate)
ORDER BY loan_id, payment_number;


-- Q26: Loan portfolio risk concentration analysis
-- Skills: PERCENTILE_CONT, risk bucketing, Herfindahl index
WITH loan_risk AS (
    SELECT
        l.loan_id,
        l.loan_type,
        l.principal_amount,
        l.remaining_balance,
        l.interest_rate,
        cs.credit_score,
        CASE
            WHEN cs.credit_score >= 750 THEN 'Prime'
            WHEN cs.credit_score >= 670 THEN 'Near-Prime'
            WHEN cs.credit_score >= 580 THEN 'Sub-Prime'
            ELSE 'Deep Sub-Prime'
        END AS risk_tier,
        l.remaining_balance * l.interest_rate / 100.0 AS annual_interest_income,
        CASE
            WHEN l.loan_status = 'defaulted' THEN 1
            ELSE 0
        END AS is_defaulted
    FROM core.loans l
    JOIN core.accounts a    ON l.account_id = a.account_id
    LEFT JOIN core.credit_scores cs ON a.customer_id = cs.customer_id
                                    AND cs.score_date = (
                                        SELECT MAX(cs2.score_date)
                                        FROM core.credit_scores cs2
                                        WHERE cs2.customer_id = a.customer_id
                                    )
)
SELECT
    risk_tier,
    loan_type,
    COUNT(*)                                            AS loan_count,
    SUM(remaining_balance)                              AS total_exposure,
    ROUND(AVG(interest_rate), 3)                        AS avg_rate,
    ROUND(
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY remaining_balance),
        2
    )                                                   AS median_balance,
    ROUND(
        PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY remaining_balance),
        2
    )                                                   AS p95_balance,
    SUM(is_defaulted)                                   AS defaults,
    ROUND(SUM(is_defaulted) * 100.0 / COUNT(*), 3)      AS default_rate_pct,
    SUM(annual_interest_income)                          AS annual_income,
    -- Herfindahl concentration index (sum of squared market shares)
    ROUND(
        SUM(POWER(remaining_balance / NULLIF(SUM(remaining_balance) OVER (), 0), 2)) * 10000,
        2
    )                                                   AS hhi_contribution
FROM loan_risk
GROUP BY risk_tier, loan_type
ORDER BY total_exposure DESC;


-- **************************************************************************
-- SECTION 13: ADVANCED SET OPERATIONS AND ANTI-PATTERNS
-- **************************************************************************

-- Q27: Customers with accounts but ZERO transactions (orphan detection)
-- Skills: NOT EXISTS anti-join, LEFT JOIN/IS NULL alternative shown
SELECT
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    c.email,
    c.created_at                        AS customer_since,
    CURRENT_DATE - c.created_at::DATE   AS days_as_customer,
    COUNT(a.account_id)                 AS num_accounts,
    SUM(a.current_balance)              AS total_balance
FROM core.customers c
JOIN core.accounts a ON c.customer_id = a.customer_id
WHERE NOT EXISTS (
    SELECT 1
    FROM core.transactions t
    WHERE t.account_id = a.account_id
)
GROUP BY c.customer_id, c.first_name, c.last_name, c.email, c.created_at
ORDER BY days_as_customer DESC;


-- Q28: Find customers who transact at EVERY branch (relational division)
-- Skills: Relational division, COUNT(DISTINCT) = total check
SELECT
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    COUNT(DISTINCT a.branch_id)         AS branches_used,
    (SELECT COUNT(*) FROM core.branches) AS total_branches
FROM core.customers c
JOIN core.accounts a     ON c.customer_id = a.customer_id
JOIN core.transactions t ON a.account_id = t.account_id
GROUP BY c.customer_id, c.first_name, c.last_name
HAVING COUNT(DISTINCT a.branch_id) = (SELECT COUNT(*) FROM core.branches);


-- Q29: EXCEPT and INTERSECT — customers with savings but NOT checking accounts
-- Skills: Set operations on subqueries
SELECT c.customer_id, c.first_name || ' ' || c.last_name AS customer_name, 'Savings Only' AS category
FROM core.customers c
WHERE c.customer_id IN (
    SELECT customer_id FROM core.accounts WHERE account_type = 'savings'
    EXCEPT
    SELECT customer_id FROM core.accounts WHERE account_type = 'checking'
)

UNION ALL

SELECT c.customer_id, c.first_name || ' ' || c.last_name, 'Both'
FROM core.customers c
WHERE c.customer_id IN (
    SELECT customer_id FROM core.accounts WHERE account_type = 'savings'
    INTERSECT
    SELECT customer_id FROM core.accounts WHERE account_type = 'checking'
)
ORDER BY category, customer_id;


-- **************************************************************************
-- SECTION 14: JSON AND ARRAY OPERATIONS
-- **************************************************************************

-- Q30: Build customer 360 profile as JSON
-- Skills: JSON aggregation, jsonb_build_object, subquery in SELECT
SELECT
    jsonb_build_object(
        'customer_id', c.customer_id,
        'name', c.first_name || ' ' || c.last_name,
        'email', c.email,
        'member_since', c.created_at,
        'accounts', (
            SELECT jsonb_agg(jsonb_build_object(
                'account_id', a.account_id,
                'type', a.account_type,
                'balance', a.current_balance,
                'status', a.account_status,
                'last_txn', (
                    SELECT MAX(t.transaction_date)
                    FROM core.transactions t
                    WHERE t.account_id = a.account_id
                )
            ) ORDER BY a.current_balance DESC)
            FROM core.accounts a
            WHERE a.customer_id = c.customer_id
        ),
        'total_balance', (
            SELECT SUM(a2.current_balance)
            FROM core.accounts a2
            WHERE a2.customer_id = c.customer_id
        ),
        'credit_score', (
            SELECT cs.credit_score
            FROM core.credit_scores cs
            WHERE cs.customer_id = c.customer_id
            ORDER BY cs.score_date DESC
            LIMIT 1
        ),
        'active_loans', (
            SELECT COUNT(*)
            FROM core.loans l
            JOIN core.accounts a3 ON l.account_id = a3.account_id
            WHERE a3.customer_id = c.customer_id
              AND l.loan_status = 'active'
        )
    ) AS customer_360_profile
FROM core.customers c
WHERE c.customer_id IN (
    SELECT customer_id FROM core.accounts
    GROUP BY customer_id
    HAVING SUM(current_balance) > 50000
)
LIMIT 20;


-- Q31: Unnest and analyze transaction tags/metadata stored as arrays
-- Skills: UNNEST, ARRAY operations, array_agg
WITH tagged_txns AS (
    SELECT
        t.transaction_id,
        t.account_id,
        t.amount,
        t.transaction_date,
        -- Simulate tags from description parsing
        CASE
            WHEN t.description ILIKE '%payroll%' THEN ARRAY['payroll','recurring','income']
            WHEN t.description ILIKE '%rent%'    THEN ARRAY['rent','recurring','expense']
            WHEN t.description ILIKE '%atm%'     THEN ARRAY['atm','cash','withdrawal']
            WHEN t.description ILIKE '%transfer%' THEN ARRAY['transfer','internal']
            ELSE ARRAY['general']
        END AS tags
    FROM core.transactions t
)
SELECT
    tag,
    COUNT(*)                          AS txn_count,
    SUM(amount)                       AS total_amount,
    ROUND(AVG(amount), 2)             AS avg_amount,
    COUNT(DISTINCT account_id)        AS unique_accounts,
    MIN(transaction_date)             AS first_seen,
    MAX(transaction_date)             AS last_seen
FROM tagged_txns, UNNEST(tags) AS tag
GROUP BY tag
ORDER BY txn_count DESC;


-- **************************************************************************
-- SECTION 15: ADVANCED SUBQUERY PATTERNS
-- **************************************************************************

-- Q32: Correlated subquery — accounts performing above their branch average
-- Skills: Correlated subquery, percentile comparison
SELECT
    a.account_id,
    a.account_number,
    a.branch_id,
    b.branch_name,
    a.current_balance,
    branch_avg.avg_balance         AS branch_avg_balance,
    ROUND(
        (a.current_balance - branch_avg.avg_balance) * 100.0
        / NULLIF(branch_avg.avg_balance, 0),
        2
    )                              AS pct_above_branch_avg,
    CASE
        WHEN a.current_balance > branch_avg.avg_balance * 2 THEN 'Star Performer'
        WHEN a.current_balance > branch_avg.avg_balance * 1.5 THEN 'Above Average'
        WHEN a.current_balance > branch_avg.avg_balance THEN 'Slightly Above'
        ELSE 'Below Average'
    END                            AS performance_tier
FROM core.accounts a
JOIN core.branches b ON a.branch_id = b.branch_id
CROSS JOIN LATERAL (
    SELECT AVG(a2.current_balance) AS avg_balance
    FROM core.accounts a2
    WHERE a2.branch_id = a.branch_id
      AND a2.account_status = 'active'
) branch_avg
WHERE a.account_status = 'active'
  AND a.current_balance > branch_avg.avg_balance
ORDER BY pct_above_branch_avg DESC;


-- Q33: Investment portfolio Sharpe ratio estimation
-- Skills: Statistical functions, risk-adjusted returns
WITH daily_returns AS (
    SELECT
        ip.portfolio_id,
        ip.portfolio_name,
        iv.valuation_date,
        iv.total_value,
        LAG(iv.total_value) OVER (
            PARTITION BY ip.portfolio_id
            ORDER BY iv.valuation_date
        )                                                    AS prev_value,
        (iv.total_value - LAG(iv.total_value) OVER (
            PARTITION BY ip.portfolio_id
            ORDER BY iv.valuation_date
        )) / NULLIF(LAG(iv.total_value) OVER (
            PARTITION BY ip.portfolio_id
            ORDER BY iv.valuation_date
        ), 0)                                                AS daily_return
    FROM core.investment_portfolios ip
    JOIN core.investment_valuations iv ON ip.portfolio_id = iv.portfolio_id
)
SELECT
    portfolio_id,
    portfolio_name,
    COUNT(*)                                                  AS trading_days,
    ROUND(AVG(daily_return) * 252, 6)                         AS annualized_return,
    ROUND(STDDEV(daily_return) * SQRT(252), 6)                AS annualized_volatility,
    -- Sharpe Ratio (assuming 4% risk-free rate)
    ROUND(
        (AVG(daily_return) * 252 - 0.04)
        / NULLIF(STDDEV(daily_return) * SQRT(252), 0),
        4
    )                                                         AS sharpe_ratio,
    -- Sortino Ratio (downside deviation only)
    ROUND(
        (AVG(daily_return) * 252 - 0.04)
        / NULLIF(
            STDDEV(daily_return) FILTER (WHERE daily_return < 0) * SQRT(252),
            0
        ),
        4
    )                                                         AS sortino_ratio,
    -- Max drawdown estimation
    ROUND(MIN(daily_return), 6)                               AS worst_day,
    ROUND(MAX(daily_return), 6)                               AS best_day,
    -- Skewness (negative = fat left tail = more crash risk)
    ROUND(
        AVG(POWER((daily_return - AVG(daily_return) OVER ()) / NULLIF(STDDEV(daily_return) OVER (), 0), 3)),
        4
    )                                                         AS skewness
FROM daily_returns
WHERE daily_return IS NOT NULL
GROUP BY portfolio_id, portfolio_name
ORDER BY sharpe_ratio DESC NULLS LAST;


-- Q34: Customer lifetime value prediction using weighted recency model
-- Skills: Mathematical functions, predictive scoring
WITH customer_history AS (
    SELECT
        c.customer_id,
        c.first_name || ' ' || c.last_name AS customer_name,
        MIN(t.transaction_date)              AS first_txn,
        MAX(t.transaction_date)              AS last_txn,
        COUNT(t.transaction_id)              AS total_txns,
        SUM(t.amount)                        AS total_revenue,
        AVG(t.amount)                        AS avg_txn_value,
        EXTRACT(EPOCH FROM (MAX(t.transaction_date) - MIN(t.transaction_date))) / 86400.0 AS tenure_days,
        EXTRACT(EPOCH FROM (CURRENT_TIMESTAMP - MAX(t.transaction_date))) / 86400.0 AS recency_days
    FROM core.customers c
    JOIN core.accounts a     ON c.customer_id = a.customer_id
    JOIN core.transactions t ON a.account_id = t.account_id
    GROUP BY c.customer_id, c.first_name, c.last_name
    HAVING COUNT(t.transaction_id) >= 5  -- minimum transaction threshold
)
SELECT
    customer_id,
    customer_name,
    total_txns,
    ROUND(total_revenue, 2)                                    AS total_revenue,
    ROUND(avg_txn_value, 2)                                    AS avg_txn_value,
    ROUND(tenure_days, 0)                                      AS tenure_days,
    ROUND(recency_days, 0)                                     AS recency_days,
    -- Purchase frequency (txns per month)
    ROUND(total_txns * 30.0 / GREATEST(tenure_days, 1), 2)    AS monthly_frequency,
    -- Weighted CLV = avg_value * frequency * expected_lifespan * recency_weight
    ROUND(
        avg_txn_value
        * (total_txns * 365.0 / GREATEST(tenure_days, 1))     -- annualized frequency
        * 3                                                     -- 3-year horizon
        * EXP(-0.01 * recency_days)                            -- exponential recency decay
    , 2)                                                       AS predicted_3yr_clv,
    -- CLV tier
    CASE
        WHEN avg_txn_value * (total_txns * 365.0 / GREATEST(tenure_days, 1)) * 3 * EXP(-0.01 * recency_days) > 100000
        THEN 'Platinum'
        WHEN avg_txn_value * (total_txns * 365.0 / GREATEST(tenure_days, 1)) * 3 * EXP(-0.01 * recency_days) > 50000
        THEN 'Gold'
        WHEN avg_txn_value * (total_txns * 365.0 / GREATEST(tenure_days, 1)) * 3 * EXP(-0.01 * recency_days) > 10000
        THEN 'Silver'
        ELSE 'Bronze'
    END                                                        AS clv_tier
FROM customer_history
ORDER BY predicted_3yr_clv DESC;


-- Q35: Comprehensive data quality audit across all core tables
-- Skills: UNION ALL, information_schema, meta-analysis
SELECT
    'customers' AS table_name,
    COUNT(*) AS total_rows,
    COUNT(*) - COUNT(email) AS null_emails,
    COUNT(*) - COUNT(phone) AS null_phones,
    COUNT(*) FILTER (WHERE email !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$') AS invalid_emails,
    COUNT(DISTINCT customer_id) AS unique_pks,
    CASE WHEN COUNT(*) = COUNT(DISTINCT customer_id) THEN 'PASS' ELSE 'FAIL — DUPLICATES' END AS pk_check,
    MIN(created_at)::DATE AS earliest_record,
    MAX(created_at)::DATE AS latest_record
FROM core.customers

UNION ALL

SELECT
    'accounts',
    COUNT(*),
    0, 0, 0,
    COUNT(DISTINCT account_id),
    CASE WHEN COUNT(*) = COUNT(DISTINCT account_id) THEN 'PASS' ELSE 'FAIL' END,
    MIN(opened_date)::DATE,
    MAX(opened_date)::DATE
FROM core.accounts

UNION ALL

SELECT
    'transactions',
    COUNT(*),
    COUNT(*) - COUNT(description) AS null_desc,
    0, 0,
    COUNT(DISTINCT transaction_id),
    CASE WHEN COUNT(*) = COUNT(DISTINCT transaction_id) THEN 'PASS' ELSE 'FAIL' END,
    MIN(transaction_date)::DATE,
    MAX(transaction_date)::DATE
FROM core.transactions

UNION ALL

SELECT
    'loans',
    COUNT(*),
    0, 0,
    COUNT(*) FILTER (WHERE remaining_balance < 0) AS negative_balances,
    COUNT(DISTINCT loan_id),
    CASE WHEN COUNT(*) = COUNT(DISTINCT loan_id) THEN 'PASS' ELSE 'FAIL' END,
    MIN(start_date)::DATE,
    MAX(start_date)::DATE
FROM core.loans

ORDER BY table_name;


-- ============================================================================
-- END OF ADVANCED QUERIES — 35 production-grade analytical patterns
-- ============================================================================
-- Skills demonstrated:
--   Window Functions:  RANK, DENSE_RANK, ROW_NUMBER, NTILE, PERCENT_RANK,
--                      LAG, LEAD, running SUM, moving AVG, STDDEV, named WINDOWs
--   Recursive CTEs:    Org hierarchy, money trail graph traversal
--   Segmentation:      RFM analysis with business labels
--   Cohort Analysis:   Monthly retention matrix, churn prediction features
--   Fraud Detection:   Velocity checks, structuring detection, round-trip layering
--   Time-Series:       YoY/MoM growth, cumulative targets, rolling averages
--   GROUPING SETS:     Multi-dimensional summaries, CUBE, ROLLUP
--   LATERAL Joins:     Top-N per group, correlated optimization
--   Gap & Island:      Consecutive streak detection, inactivity gap analysis
--   Pivots:            FILTER-based cross-tabulation, scorecard generation
--   Statistical:       Z-score anomaly detection, Sharpe/Sortino ratios, CLV
--   JSON Operations:   Customer 360 profile, jsonb_build_object, jsonb_agg
--   Set Operations:    EXCEPT, INTERSECT, relational division
--   Data Quality:      Regex validation, null audits, PK integrity checks
-- ============================================================================