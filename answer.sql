---------------------------------------------------------
-- CREATE RAW DATA
---------------------------------------------------------

DROP TABLE IF EXISTS raw_customers;
CREATE TABLE raw_customers (
    customer_id     INT PRIMARY KEY,
    company_name    VARCHAR(255),
    country         VARCHAR(100),
    signup_date     VARCHAR(50)  --  ::DATE
);

DROP TABLE IF EXISTS raw_subscriptions;
CREATE TABLE raw_subscriptions (
    sub_id          INT PRIMARY KEY,
    customer_id     INT,
    plan_type       VARCHAR(50),  -- 'Monthly', 'Annual'
    start_date      VARCHAR(50),
    end_date        VARCHAR(50),  -- Can be null if it is active
    amount          VARCHAR(50)   -- ::NUMERIC
);

-- 3. Kreiranje tabele raw_transactions
DROP TABLE IF EXISTS raw_transactions;
CREATE TABLE raw_transactions (
    tx_id           INT,          -- NOT pk, because I need to simualted duplicates for staging layer - ROW_NUMBER() test
    sub_id          INT,
    tx_date         VARCHAR(50),
    status          VARCHAR(50)   -- 'Success', 'Failed', 'Refunded'
);

---------------------------------------------------------
-- INSERT DATA
---------------------------------------------------------

INSERT INTO raw_customers (customer_id, company_name, country, signup_date) VALUES
(1, '  Tech Solutions ', 'USA', '2023-01-15'),
(2, 'Global Corp', '  Germany ', '2023-02-10');

INSERT INTO raw_subscriptions (sub_id, customer_id, plan_type, start_date, end_date, amount) VALUES
(101, 1, 'Monthly', '2023-01-20', '2023-02-20', '29.99'),
(102, 1, 'Annual', '2023-02-21', NULL, '299.00'),
(103, 2, 'Monthly', '2023-02-15', '2023-03-20', '29.99');

INSERT INTO raw_transactions (tx_id, sub_id, tx_date, status) VALUES
(5001, 101, '2023-01-20', 'Success'),
(5002, 101, '2023-02-20', 'Success'),
(5003, 102, '2023-02-21', 'Success'),
(5003, 102, '2023-02-21', 'Success'); 

---------------------------------------------------------
-- CREATE SCHEMAS
---------------------------------------------------------

CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS dwh;
CREATE SCHEMA IF NOT EXISTS marts;
CREATE SCHEMA IF NOT EXISTS dq;  

-- STAGING

DROP TABLE IF EXISTS staging.stg_customers;
CREATE TABLE staging.stg_customers AS
SELECT
    customer_id,
    TRIM(company_name)              AS company_name,
    TRIM(country)                   AS country,
    signup_date::DATE               AS signup_date,
    NOW()                           AS _loaded_at
FROM raw_customers;

DROP TABLE IF EXISTS staging.stg_subscriptions;
CREATE TABLE staging.stg_subscriptions AS
SELECT
    sub_id,
    customer_id,
    TRIM(plan_type)                 AS plan_type,
    start_date::DATE                AS start_date,
    end_date::DATE                  AS end_date,
    amount::NUMERIC(12,2)           AS amount,
    NOW()                           AS _loaded_at
FROM raw_subscriptions
WHERE TRIM(plan_type) IN ('Monthly','Annual');

-- 1c. Staging: transactions — DEDUPLICATED
DROP TABLE IF EXISTS staging.stg_transactions;
CREATE TABLE staging.stg_transactions AS
WITH ranked AS (
    SELECT
        tx_id,
        sub_id,
        tx_date::DATE               AS tx_date,
        TRIM(status)                AS status,
        ROW_NUMBER() OVER (
            PARTITION BY tx_id
            ORDER BY tx_date DESC   -- keep the most recent copy
        )                           AS rn
    FROM raw_transactions
	WHERE TRIM(status) IN ('Success', 'Failed', 'Refunded')
)
SELECT
    tx_id,
    sub_id,
    tx_date,
    status,
    NOW()                           AS _loaded_at
FROM ranked
WHERE rn = 1;

-- DATA CHECK

DROP TABLE IF EXISTS dq.dq_log;
CREATE TABLE dq.dq_log (
    check_id        SERIAL PRIMARY KEY,
    checked_at      TIMESTAMP DEFAULT NOW(),
    layer           TEXT,
    table_name      TEXT,
    check_name      TEXT,
    severity        TEXT,   -- 'ERROR' | 'WARNING'
    failed_rows     INT,
    sample_ids      TEXT
);



-- CHECK 1: Null primary keys in customers
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_customers', 'null_customer_id', 'ERROR',
    COUNT(*),
    STRING_AGG(customer_id::TEXT, ', ' ORDER BY customer_id) FILTER (WHERE customer_id IS NULL)
FROM staging.stg_customers
WHERE customer_id IS NULL
HAVING COUNT(*) > 0;

-- CHECK 2: Null primary keys in subscriptions
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_subscriptions', 'null_sub_id', 'ERROR',
    COUNT(*), NULL
FROM staging.stg_subscriptions
WHERE sub_id IS NULL
HAVING COUNT(*) > 0;

-- CHECK 3: Subscriptions with no matching customer (referential integrity)
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_subscriptions', 'orphan_customer_id', 'ERROR',
    COUNT(*),
    STRING_AGG(s.sub_id::TEXT, ', ')
FROM staging.stg_subscriptions s
LEFT JOIN staging.stg_customers c USING (customer_id)
WHERE c.customer_id IS NULL
HAVING COUNT(*) > 0;

-- CHECK 4: Transactions with no matching subscription
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_transactions', 'orphan_sub_id', 'ERROR',
    COUNT(*),
    STRING_AGG(t.tx_id::TEXT, ', ')
FROM staging.stg_transactions t
LEFT JOIN staging.stg_subscriptions s USING (sub_id)
WHERE s.sub_id IS NULL
HAVING COUNT(*) > 0;

-- CHECK 5: Invalid plan_type values
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_subscriptions', 'invalid_plan_type', 'WARNING',
    COUNT(*),
    STRING_AGG(DISTINCT plan_type, ', ')
FROM staging.stg_subscriptions
WHERE plan_type NOT IN ('Monthly', 'Annual')
HAVING COUNT(*) > 0;

-- CHECK 6: Invalid transaction status values
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_transactions', 'invalid_tx_status', 'WARNING',
    COUNT(*),
    STRING_AGG(DISTINCT status, ', ')
FROM staging.stg_transactions
WHERE status NOT IN ('Success', 'Failed', 'Refunded')
HAVING COUNT(*) > 0;

-- CHECK 7: end_date before start_date
INSERT INTO dq.dq_log (layer, table_name, check_name, severity, failed_rows, sample_ids)
SELECT
    'STAGING', 'stg_subscriptions', 'end_before_start', 'ERROR',
    COUNT(*),
    STRING_AGG(sub_id::TEXT, ', ')
FROM staging.stg_subscriptions
WHERE end_date IS NOT NULL
  AND end_date < start_date
HAVING COUNT(*) > 0;

-- DWH
DROP VIEW IF EXISTS marts.dm_sales_performance;
DROP TABLE IF EXISTS dwh.fact_transactions;
DROP TABLE IF EXISTS dwh.dim_subscriptions;
DROP TABLE IF EXISTS dwh.dim_customers;

CREATE TABLE dwh.dim_customers (
    customer_sk     SERIAL PRIMARY KEY,    -- surrogate key
    customer_id     INT         NOT NULL UNIQUE,
    company_name    TEXT        NOT NULL,
    country         TEXT,
    signup_date     DATE,
    _loaded_at      TIMESTAMP
);

INSERT INTO dwh.dim_customers
    (customer_id, company_name, country, signup_date, _loaded_at)
SELECT
    customer_id,
    company_name,
    country,
    signup_date,
    _loaded_at
FROM staging.stg_customers;


-- 3b. Dimension: Subscriptions

CREATE TABLE dwh.dim_subscriptions (
    subscription_sk     SERIAL PRIMARY KEY,
    sub_id              INT         NOT NULL UNIQUE,
    customer_sk         INT         REFERENCES dwh.dim_customers(customer_sk),
    plan_type           TEXT,
    start_date          DATE,
    end_date            DATE,
    amount              NUMERIC(12,2),
    duration_months       INT,
    _loaded_at          TIMESTAMP
);

INSERT INTO dwh.dim_subscriptions
    (sub_id, customer_sk, plan_type, start_date, end_date, amount, duration_months, _loaded_at)
SELECT
    s.sub_id,
    c.customer_sk,
    s.plan_type,
    s.start_date,
    s.end_date,
    s.amount,
    EXTRACT(YEAR FROM AGE(COALESCE(s.end_date, CURRENT_DATE), s.start_date)) * 12
    + EXTRACT(MONTH FROM AGE(COALESCE(s.end_date, CURRENT_DATE), s.start_date))
    + CASE 
        WHEN EXTRACT(DAY FROM AGE(COALESCE(s.end_date, CURRENT_DATE), s.start_date)) > 0 
        THEN 1 
        ELSE 0 
      END AS duration_months,
    NOW()
FROM staging.stg_subscriptions s
JOIN dwh.dim_customers c USING (customer_id);


-- 3c. Fact: Transactions

CREATE TABLE dwh.fact_transactions (
    tx_sk               SERIAL PRIMARY KEY,
    tx_id               INT         NOT NULL UNIQUE,
    subscription_sk     INT         REFERENCES dwh.dim_subscriptions(subscription_sk),
    tx_date             DATE,
    status              TEXT,
    _loaded_at          TIMESTAMP
);

INSERT INTO dwh.fact_transactions
    (tx_id, subscription_sk, tx_date, status, _loaded_at)
SELECT
    t.tx_id,
    ds.subscription_sk,
    t.tx_date,
    t.status,
    t._loaded_at
FROM staging.stg_transactions t
JOIN dwh.dim_subscriptions ds USING (sub_id);

-- MARTS

CREATE VIEW marts.dm_sales_performance AS
SELECT
    s.sub_id,
    c.company_name,
    c.country,
    s.plan_type,
    s.start_date,
    s.end_date,
    s.duration_months,
    COUNT(f.tx_sk) FILTER (WHERE f.status = 'Success') AS total_successful_payments
FROM dwh.dim_subscriptions s
JOIN dwh.dim_customers c ON s.customer_sk = c.customer_sk
LEFT JOIN dwh.fact_transactions f ON s.subscription_sk = f.subscription_sk
GROUP BY 
    s.sub_id,
    c.company_name,
    c.country,
    s.plan_type,
    s.start_date,
    s.end_date,
    s.duration_months
ORDER BY s.sub_id;

-- TASKS

-- MRR by month
WITH subscription_months AS (
    SELECT
        s.sub_id,
        s.plan_type,
        s.amount,
        s.start_date,
        COALESCE(s.end_date, CURRENT_DATE) AS end_date,
        -- generišemo sve mesece u kojima je pretplata aktivna
        generate_series(
            date_trunc('month', s.start_date),
            date_trunc('month', COALESCE(s.end_date, CURRENT_DATE)),
            interval '1 month'
        ) AS month
    FROM dwh.dim_subscriptions s
)
SELECT
    month::DATE AS month,
    SUM(
        CASE 
            WHEN plan_type = 'Annual' THEN amount / 12
            ELSE amount
        END
    ) AS mrr
FROM subscription_months
GROUP BY month
ORDER BY month;

-- Cumulative LTV by customer
WITH subscription_revenue AS (
    SELECT
        c.customer_sk,
        c.company_name,
        date_trunc('month', gs.month)::DATE AS month,
        CASE 
            WHEN s.plan_type = 'Annual' THEN s.amount / 12
            ELSE s.amount
        END AS monthly_revenue
    FROM dwh.dim_customers c
    JOIN dwh.dim_subscriptions s ON s.customer_sk = c.customer_sk
    CROSS JOIN LATERAL generate_series(
        date_trunc('month', s.start_date),
        date_trunc('month', COALESCE(s.end_date, CURRENT_DATE)),
        interval '1 month'
    ) AS gs(month)
)
SELECT
    customer_sk,
    company_name,
    month,
    SUM(monthly_revenue) OVER (PARTITION BY customer_sk ORDER BY month 
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cumulative_ltv
FROM subscription_revenue
ORDER BY customer_sk, month;