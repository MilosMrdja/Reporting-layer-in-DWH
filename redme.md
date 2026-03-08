# Script Overview

The project uses four schemas: public, staging, dwh, and marts. I applied a Kimball-style star schema architecture for this CRM problem, which allowed me to explore and apply key data warehousing concepts such as facts, dimensions, surrogate keys, and conformed dimensions.

## Setup

The script provided can be copied and executed in its entirety. It is important to note that you must first create a local database and then run the script within that database.

Note: The solution could have been divided into multiple scripts to improve modularity and readability, but I chose to keep everything in a single script because it makes it simpler to demonstrate and explain how to run the solution.

# Public Schema

The public schema contains the raw source data. For this project, I created raw tables (raw_customers, raw_subscriptions, raw_transactions) and populated them with dummy data. This approach made it easier to test the pipeline logic and validate results during development.

# Staging Layer

The staging layer acts as a landing zone. Here, data from the raw tables is copied with minimal transformation—mainly basic type casting, trimming, and deduplication. Deduplication was a key challenge in this project, which we resolved using ROW_NUMBER() to keep the latest records per primary key.

Important characteristics of staging:

- Temporary and overwritten on every pipeline run

- Data is not trusted yet; analysts should never query staging tables directly

- Only basic cleaning is performed to prepare for deeper transformations

# DWH Layer

The data warehouse (DWH) layer is the central repository of cleaned, validated, and modeled data. In this layer, data is organized into dimensions (e.g., dim_customers, dim_subscriptions) and fact tables (e.g., fact_transactions), forming a star schema.

Key points about DWH:

- Represents the single source of truth for the organization

- Stable and reliable, ready to be queried for business reporting and analytics

- Can be integrated with schedulers (e.g., Airflow, dbt, cron) to trigger alerts when data quality checks in the optional dq layer report severity = 'ERROR'

# Marts Layer

The marts layer is designed for business users and BI tools (Tableau, Power BI, Looker). It contains views or tables that join DWH objects into business-friendly formats. For example, the dm_sales_performance view joins customers, subscriptions, and transactions into a ready-to-use dataset.

- Non-technical users should only query marts

- Mart tables/views aggregate and simplify data to answer business questions, hiding underlying complexities

# Optional DQ Layer

The Data Quality (DQ) layer is optional but useful for validating data before it reaches the warehouse. It contains checks on nulls, referential integrity, invalid statuses, and other constraints.

- Can be implemented as a separate schema or as a table within DWH

- Modular and readable, making maintenance easier

- Enables automatic scheduling and alerting based on severity (ERROR, WARNING)

# Kimball-Style Star Schema

- The fact table (e.g., fact_transactions) is always the central table

- Surrounding dimension tables provide context (e.g., customer details, subscription details)

- This forms the classic star pattern: a central fact table connected to multiple dimensions

- Star schema enables efficient querying, aggregation, and reporting for analytics

---

## Author: Milos Mrdja
