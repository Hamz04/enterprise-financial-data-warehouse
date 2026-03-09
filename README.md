# Enterprise Financial Data Warehouse

> A production-grade PostgreSQL data warehouse demonstrating Medallion Architecture, advanced SQL patterns, and enterprise-level database engineering for the financial services domain.

![PostgreSQL](https://img.shields.io/badge/PostgreSQL-15+-blue?logo=postgresql)
![SQL](https://img.shields.io/badge/SQL-Advanced-green)
![Architecture](https://img.shields.io/badge/Architecture-Medallion-orange)
![Tables](https://img.shields.io/badge/Tables-27+-purple)
![Queries](https://img.shields.io/badge/Queries-35+-red)
![Lines of SQL](https://img.shields.io/badge/SQL%20Lines-8000+-black)

---

## Table of Contents

- [Overview](#overview)
- [Architecture](#architecture)
- [Entity Relationship Diagram](#entity-relationship-diagram)
- [Project Structure](#project-structure)
- [Technical Highlights](#technical-highlights)
- [Schema Design](#schema-design)
- [Medallion Architecture](#medallion-architecture)
- [Advanced Query Catalog](#advanced-query-catalog)
- [Stored Procedures & Functions](#stored-procedures--functions)
- [Triggers & Audit System](#triggers--audit-system)
- [Performance Optimization](#performance-optimization)
- [Getting Started](#getting-started)
- [Sample Queries](#sample-queries)
- [Skills Demonstrated](#skills-demonstrated)

---

## Overview

This project simulates a complete **enterprise banking data warehouse** serving a multi-branch financial institution with 5,000+ customers, 12,000 accounts, and 100,000+ transactions. It demonstrates the full lifecycle of data warehouse development:

- **Schema Design**: 27+ normalized tables with ENUMs, domains, constraints, and partitioning
- **ETL Pipeline**: Medallion Architecture (Bronze -> Silver -> Gold) with SCD Type-2
- **Analytics**: 35+ production-grade analytical queries covering fraud detection, RFM segmentation, cohort analysis, and financial risk modeling
- **Automation**: 11 trigger functions for audit trails, balance reconciliation, fraud alerting, and state machine enforcement
- **Performance**: 37 strategic indexes, table partitioning, EXPLAIN analysis, and monitoring views

---

## Architecture

```
+------------------------------------------------------------------+
|                    PRESENTATION LAYER                              |
|    Dashboards  |  BI Tools  |  REST API  |  Ad-hoc Reports        |
+------------------------------------------------------------------+
        |                    |                    |
+------------------------------------------------------------------+
|                      GOLD LAYER                                    |
|   Star Schema: Dimensions + Facts + Materialized Views             |
|   dim_customer | dim_account | dim_date | dim_branch               |
|   fact_transactions | fact_daily_balances | fact_loan_portfolio     |
|   mv_customer_360 | mv_branch_performance | mv_fraud_alerts        |
+------------------------------------------------------------------+
        |                    |
+------------------------------------------------------------------+
|                     SILVER LAYER                                   |
|   Cleansed & Conformed: SCD Type-2, DQ Scoring, Deduplication     |
|   dim_customer_scd2 | clean_transactions | conformed_accounts      |
+------------------------------------------------------------------+
        |
+------------------------------------------------------------------+
|                     BRONZE LAYER                                   |
|   Raw Ingestion: Staging Tables, Batch Tracking, Error Logging     |
|   stg_customers | stg_transactions | stg_accounts | stg_loans      |
+------------------------------------------------------------------+
        |
+------------------------------------------------------------------+
|                    SOURCE SYSTEMS                                   |
|   Core OLTP  |  External Feeds  |  Third-party APIs               |
+------------------------------------------------------------------+
```

---

## Entity Relationship Diagram

```
                          +------------------+
                          |    BRANCHES      |
                          +------------------+
                          | branch_id (PK)   |
                          | branch_name      |
                          | city, state      |
                          | manager_id (FK)  |---+
                          +------------------+   |
                               |  1:M             |
                    +----------+----------+       |
                    |                     |       |
             +------+------+    +---------+---+   |
             |  ACCOUNTS   |    | EMPLOYEES   |   |
             +-------------+    +-------------+   |
             | account_id  |    | employee_id |<--+
             | customer_id |    | manager_id  |---+ (self-ref)
             | branch_id   |    | branch_id   |
             | account_type|    | position    |
             | balance     |    | salary      |
             +------+------+    +-------------+
                    |  1:M
        +-----------+-----------+
        |           |           |
 +------+------+ +--+---+ +----+------+
 |TRANSACTIONS | | LOANS | |INVESTMENT|
 +-------------+ +-------+ |PORTFOLIOS|
 | txn_id      | |loan_id| +----------+
 | account_id  | |acct_id| |portfolio |
 | type        | |type   | |customer  |
 | amount      | |rate   | |strategy  |
 | date        | |term   | +-----+----+
 +-------------+ +---+---+       |
                     |      +----+------+
               +-----+----+ |VALUATIONS|
               |LOAN_PMTS | +-----------+
               +----------+ |date       |
               |payment_id| |total_value|
               |loan_id   | +-----------+
               |amount    |
               +----------+

 +-------------+    +-------------+    +-------------+
 | CUSTOMERS   |    |CREDIT_SCORES|    | FRAUD_ALERTS|
 +-------------+    +-------------+    +-------------+
 | customer_id |--->| customer_id |    | account_id  |
 | name        |    | score       |    | alert_type  |
 | email       |    | date        |    | severity    |
 | risk_rating |    | source      |    | description |
 +-------------+    +-------------+    +------+------+
                                              |
                                       +------+------+
                                       |  AUDIT_LOG  |
                                       +-------------+
                                       | table_name  |
                                       | action      |
                                       | old_values  |
                                       | new_values  |
                                       +-------------+
```

---

## Project Structure

```
enterprise-financial-data-warehouse/
|
|-- schema/
|   |-- 01_schema.sql                  # Core schema: 27 tables, ENUMs, domains, constraints
|   |-- 02_bronze_layer.sql            # Raw ingestion: staging tables, batch tracking
|   |-- 03_silver_layer.sql            # Cleansed data: SCD Type-2, DQ scoring, ETL
|   |-- 04_gold_layer.sql              # Analytics: star schema, materialized views
|   |-- 05_advanced_queries.sql        # 35+ analytical queries across 15 categories
|   |-- 06_stored_procedures.sql       # 11 procedures/functions: ETL, reporting, fraud
|   |-- 07_triggers_audit.sql          # 11 trigger functions: audit, balance, alerts
|   |-- 08_performance_optimization.sql # 37 indexes, partitioning, EXPLAIN analysis
|   |-- 09_sample_data.sql             # 140K+ rows of realistic financial data
|
|-- README.md                          # This file
```

---

## Technical Highlights

| Category | Details |
|---|---|
| **Database** | PostgreSQL 15+ |
| **Tables** | 27+ core tables + staging + dimensions + facts |
| **Architecture** | Medallion (Bronze/Silver/Gold) + Star Schema |
| **SQL Lines** | 8,000+ lines of production-grade SQL |
| **Queries** | 35+ advanced analytical queries |
| **Procedures** | 5 stored procedures + 6 functions |
| **Triggers** | 11 trigger functions, 15+ trigger bindings |
| **Indexes** | 37 strategic indexes (B-tree, BRIN, partial, covering) |
| **Data Volume** | 140K+ sample rows across all tables |
| **Partitioning** | Range partitioning on transactions by month |
| **SCD** | Slowly Changing Dimension Type-2 implementation |

---

## Schema Design

### Core Tables (01_schema.sql)

The operational schema uses **Third Normal Form (3NF)** with these key design decisions:

- **Custom ENUM types** for type safety: `account_type_enum`, `transaction_type_enum`, `loan_type_enum`, `loan_status_enum`, `risk_rating_enum`, etc.
- **Custom DOMAIN types** for reusable validation: `email_domain`, `phone_domain`, `money_positive`, `percentage`, `ssn_hash`
- **Table partitioning** on `transactions` by month (range partitioning)
- **Referential integrity** with foreign keys, ON DELETE constraints, and CHECK constraints
- **JSONB columns** for flexible metadata storage (audit trail, portfolio allocations)

### Key Tables

| Table | Rows | Description |
|---|---|---|
| `customers` | 5,000 | Customer profiles with PII, risk ratings |
| `accounts` | 12,000 | Multi-type accounts (checking, savings, CD, IRA, money market) |
| `transactions` | 100,000 | Partitioned by month, 15 transaction types |
| `loans` | 2,000 | 7 loan types with amortization tracking |
| `branches` | 15 | US branches with manager FK |
| `employees` | 100 | Self-referential hierarchy (manager_id) |
| `credit_scores` | 15,000 | Multi-bureau score history |
| `fraud_alerts` | Dynamic | Generated by triggers and fraud scans |
| `audit_log` | Dynamic | Full JSONB audit trail on all tables |

---

## Medallion Architecture

### Bronze Layer (02_bronze_layer.sql)
- **7 staging tables** landing raw data from source systems
- **Batch tracking** with `batch_id`, start/end times, record counts
- **Ingestion error logging** with error codes and source table tracking
- **Data lineage** columns on every staging record
- **3 validation functions** for data quality checks during ingestion

### Silver Layer (03_silver_layer.sql)
- **SCD Type-2** implementation for customer dimension (tracks historical changes)
- **Data quality scoring** (0-100) based on field completeness and format validation
- **ETL transformation procedures** with cleansing rules:
  - Email normalization (lowercase, trim)
  - Phone standardization (strip non-digits)
  - Name formatting (INITCAP)
  - State codes (uppercase)
- **Deduplication logic** with conflict resolution

### Gold Layer (04_gold_layer.sql)
- **5 Dimension tables** (customer, account, date, branch, product)
- **4 Fact tables** (transactions, daily balances, loan portfolio, monthly summary)
- **5 Materialized views** with concurrent refresh:
  - `mv_customer_360` — complete customer profile
  - `mv_branch_performance` — branch KPI scorecard
  - `mv_daily_transaction_summary` — daily aggregates
  - `mv_loan_portfolio_risk` — risk concentration matrix
  - `mv_fraud_alerts` — active fraud alert dashboard
- **Gold pipeline procedures** for incremental refresh

---

## Advanced Query Catalog

The `05_advanced_queries.sql` file contains **35 production-grade queries** organized into 15 sections:

| # | Section | Key Queries | SQL Skills |
|---|---|---|---|
| 1 | Window Functions | Customer LTV ranking, running balance, 7/30-day moving averages | RANK, DENSE_RANK, NTILE, LAG, LEAD, named WINDOWs |
| 2 | Recursive CTEs | Org hierarchy traversal, money trail graph analysis | Recursive CTE, cycle prevention, path arrays |
| 3 | RFM Segmentation | Full Recency-Frequency-Monetary scoring with business labels | NTILE, multi-CTE pipeline, segment analytics |
| 4 | Cohort Analysis | Monthly retention matrix, churn prediction feature set | DATE_TRUNC, month offsets, FILTER clause |
| 5 | Fraud Detection | Velocity detection, structuring patterns, round-trip layering | RANGE window frames, self-joins, temporal proximity |
| 6 | Time-Series | YoY/MoM growth, cumulative targets, rolling averages | LAG(n), DATE_TRUNC, conditional running totals |
| 7 | GROUPING SETS | Multi-dimensional revenue summaries, CUBE analysis | GROUPING SETS, CUBE, GROUPING() function |
| 8 | LATERAL Joins | Top-3 per account, longest inactive customer per branch | CROSS JOIN LATERAL, correlated LIMIT |
| 9 | Gap & Island | Consecutive activity streaks, anomalous gap detection | ROW_NUMBER difference method, PERCENTILE_CONT |
| 10 | Pivot Tables | Monthly transaction pivot, branch performance scorecard | FILTER-based pivoting, composite ranking |
| 11 | Advanced Windows | Z-score anomaly detection, transaction sessionization | STDDEV OVER, session ID generation |
| 12 | Loan Analytics | Amortization schedule generator, risk concentration (HHI) | GENERATE_SERIES, PMT formula, Herfindahl index |
| 13 | Set Operations | Orphan detection, relational division, EXCEPT/INTERSECT | NOT EXISTS anti-join, COUNT = total pattern |
| 14 | JSON Operations | Customer 360 JSON profile, tag analysis with UNNEST | jsonb_build_object, jsonb_agg, UNNEST |
| 15 | Data Quality | Cross-table audit with regex validation and PK checks | UNION ALL meta-query, regex patterns |

---

## Stored Procedures & Functions

### Procedures (06_stored_procedures.sql)

| Procedure | Purpose | Key Features |
|---|---|---|
| `transfer_funds()` | ACID-compliant funds transfer | Deadlock prevention (ordered locking), validation, audit logging, EXCEPTION handling |
| `run_full_pipeline()` | ETL orchestrator (Bronze->Silver->Gold) | Step-level error isolation, batch tracking, SCD Type-2 merge, MV refresh |
| `accrue_monthly_interest()` | Batch interest calculation | FOR UPDATE row locking, dry-run mode, rate-based calculation |
| `process_fraud_scan()` | Automated fraud detection | Velocity + structuring detection, severity classification, UPSERT alerts |
| `close_dormant_accounts()` | Account lifecycle management | Inactivity threshold, dry-run mode, audit trail |

### Functions

| Function | Returns | Purpose |
|---|---|---|
| `generate_account_number()` | TEXT | Checksum-validated account numbers |
| `calculate_compound_interest()` | TABLE | Period-by-period interest schedule |
| `mask_pii()` | TEXT | Data masking for email, phone, SSN, account |
| `generate_account_statement()` | TABLE | Bank statement with running balance |
| `build_dynamic_report()` | JSONB | Dynamic SQL report builder with parameterized grouping |
| `customer_portfolio_summary()` | TABLE | Formatted customer portfolio overview |

---

## Triggers & Audit System

### 11 Trigger Functions (07_triggers_audit.sql)

| Trigger | Event | Purpose |
|---|---|---|
| `fn_audit_trail()` | INSERT/UPDATE/DELETE on 6 tables | Generic audit with JSONB diff (only changed columns) |
| `fn_update_account_balance()` | INSERT/DELETE on transactions | Keeps balance in sync with ledger |
| `fn_large_transaction_alert()` | INSERT on transactions (>$10K) | BSA/AML compliance alerting |
| `fn_rapid_fire_detection()` | INSERT on transactions | Detects >3 txns in 5 minutes |
| `fn_after_hours_alert()` | INSERT on transactions | Flags significant after-hours activity |
| `fn_loan_payment_handler()` | INSERT on transactions (loan_payment) | Auto-updates loan balance, detects payoff |
| `fn_loan_overdue_check()` | UPDATE on loans.next_payment_date | Auto-flags delinquent/defaulted loans |
| `fn_validate_customer()` | BEFORE INSERT/UPDATE on customers | Email/phone normalization, format validation |
| `fn_enforce_account_status_transitions()` | BEFORE UPDATE on accounts.status | State machine: active->frozen->active, no reopening closed |
| `fn_credit_score_change_alert()` | INSERT on credit_scores | Alerts on >50-point drops, reviews loans if score <580 |
| `fn_notify_event()` | INSERT on fraud_alerts, large transactions | PostgreSQL LISTEN/NOTIFY for real-time events |

---

## Performance Optimization

### Index Strategy (08_performance_optimization.sql)

- **37 indexes** across 9 tables, each mapped to specific query patterns
- **Index types used**: B-tree (default), BRIN (time-series), Partial (filtered), Covering (INCLUDE), Functional (LOWER)
- **Documented EXPLAIN analysis** showing 10x-4000x improvements:

| Query | Before | After | Improvement |
|---|---|---|---|
| Customer LTV (Q1) | 12s | 1.2s | **10x** |
| Fraud Velocity (Q10) | 22s | 0.8s | **27x** |
| Structuring Detection (Q11) | 680K cost | 850 cost | **800x** |
| Account Statement | 485K cost | 120 cost | **4,000x** |
| Credit Score Lookup | 15K cost | 8 cost | **1,875x** |

### Additional Optimizations
- **Table partitioning** procedures for automatic monthly partition creation/archival
- **Extended statistics** for correlated columns (transaction_type + date, account + type)
- **Autovacuum tuning** per table based on churn rate
- **6 monitoring views**: index usage, table bloat, slow queries, cache hit ratio, active locks, partition stats
- **PostgreSQL configuration recommendations** for 32GB/8-core production server

---

## Getting Started

### Prerequisites

- PostgreSQL 15 or higher
- `pgcrypto` extension (for `gen_random_uuid()` and `sha256()`)
- At least 512MB RAM for sample data generation

### Installation

```bash
# 1. Clone the repository
git clone https://github.com/Hamz04/enterprise-financial-data-warehouse.git
cd enterprise-financial-data-warehouse

# 2. Create the database
createdb enterprise_financial_dw

# 3. Enable required extensions
psql -d enterprise_financial_dw -c "CREATE EXTENSION IF NOT EXISTS pgcrypto;"

# 4. Run scripts in order
for f in schema/01_schema.sql \
         schema/02_bronze_layer.sql \
         schema/03_silver_layer.sql \
         schema/04_gold_layer.sql \
         schema/05_advanced_queries.sql \
         schema/06_stored_procedures.sql \
         schema/07_triggers_audit.sql \
         schema/08_performance_optimization.sql \
         schema/09_sample_data.sql; do
    echo "Running $f..."
    psql -d enterprise_financial_dw -f "$f"
done

# 5. Verify installation
psql -d enterprise_financial_dw -c "
    SELECT 'customers' AS tbl, COUNT(*) FROM core.customers
    UNION ALL SELECT 'accounts', COUNT(*) FROM core.accounts
    UNION ALL SELECT 'transactions', COUNT(*) FROM core.transactions
    UNION ALL SELECT 'loans', COUNT(*) FROM core.loans;
"
```

---

## Sample Queries

After setup, try these queries to explore the data:

```sql
-- Customer 360 profile as JSON
SELECT * FROM reporting.customer_portfolio_summary(1);

-- Run the ETL pipeline
CALL etl.run_full_pipeline(CURRENT_DATE);

-- Generate a bank statement
SELECT * FROM core.generate_account_statement(1, '2024-01-01', '2024-03-31');

-- Dynamic branch report
SELECT reporting.build_dynamic_report('branch_summary', 'region');

-- Scan for fraud patterns
CALL core.process_fraud_scan(48, 5, 50000);

-- Calculate compound interest
SELECT * FROM core.calculate_compound_interest(100000, 5.25, 36);

-- Transfer funds (ACID-compliant)
CALL core.transfer_funds(1, 2, 1000.00, 'Test transfer');

-- Check index usage
SELECT * FROM reporting.v_index_usage WHERE usage_status = 'UNUSED';

-- Monitor table health
SELECT * FROM reporting.v_table_bloat ORDER BY dead_pct DESC;
```

---

## Skills Demonstrated

### Database Design
- Third Normal Form (3NF) schema design
- Star schema for analytics (Kimball methodology)
- Medallion Architecture (Bronze/Silver/Gold)
- Table partitioning (range by month)
- Custom ENUMs and DOMAINs
- Referential integrity with cascading rules

### SQL Mastery
- Window functions (12+ types: RANK, LAG, LEAD, NTILE, running totals, moving averages)
- Recursive CTEs (org hierarchies, graph traversal with cycle prevention)
- GROUPING SETS, CUBE, ROLLUP
- LATERAL joins for top-N-per-group
- Gap-and-island analysis
- FILTER clause aggregation
- JSONB operations (build, aggregate, diff)
- Regular expressions for validation
- Set operations (EXCEPT, INTERSECT, relational division)

### PL/pgSQL Programming
- Stored procedures with error handling (EXCEPTION blocks)
- Dynamic SQL (format + EXECUTE)
- Table-returning functions
- Cursor iteration with FOR UPDATE locking
- SCD Type-2 merge logic
- Parameterized business rules

### Data Engineering
- ETL pipeline orchestration with batch tracking
- SCD Type-2 slowly changing dimensions
- Data quality scoring and validation
- Incremental vs. full load patterns
- Materialized view refresh strategies

### Performance Engineering
- Strategic index design (B-tree, BRIN, partial, covering, functional)
- EXPLAIN plan analysis with before/after comparisons
- Query optimization patterns
- Autovacuum tuning per table
- Extended statistics for correlated columns
- Connection and memory configuration

### Operations & Monitoring
- Comprehensive audit trail system
- Real-time fraud detection triggers
- State machine enforcement
- PostgreSQL LISTEN/NOTIFY event system
- Health monitoring views (index usage, bloat, cache ratio, locks)

---

## License

MIT License - Feel free to use this as a reference or portfolio piece.

---

*Built with PostgreSQL 15+ | ~8,000 lines of production-grade SQL*