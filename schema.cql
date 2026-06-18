-- ============================================================================
--  StarHarbour / BeanFlow — Cassandra schema  (Deliverable 1)
--
--  Query-first design: one table per access pattern (Q1–Q7).
--  Each table is annotated with the query it serves.
--  See DESIGN.md for the full rationale and partition-size analysis.
-- ============================================================================

-- 3-node single-datacenter cluster (see docker-compose.yaml: datacenter1).
-- RF=3 so every partition lives on every node: survives one node down and
-- supports LOCAL_QUORUM reads/writes (2 of 3) without losing availability.
CREATE KEYSPACE IF NOT EXISTS starharbour
  WITH replication = {
    'class': 'NetworkTopologyStrategy',
    'datacenter1': 3
  };

USE starharbour;

-- ----------------------------------------------------------------------------
-- Q3 — Look up a customer profile by customer_id.
-- One row per partition. customer_id is the natural lookup key.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS customers_by_id (
    customer_id   uuid,
    full_name     text,
    email         text,
    phone         text,
    signup_date   date,
    loyalty_tier  text,
    loyalty_points int,
    PRIMARY KEY ((customer_id))
);

-- ----------------------------------------------------------------------------
-- Q4 — Look up a customer profile by email (login).
-- Alternate key handled by a second table keyed on email (Cassandra has no
-- secondary unique index we'd want on the hot login path). Duplicates the
-- profile; both tables are written together on signup / profile update.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS customers_by_email (
    email         text,
    customer_id   uuid,
    full_name     text,
    phone         text,
    signup_date   date,
    loyalty_tier  text,
    loyalty_points int,
    PRIMARY KEY ((email))
);

-- ----------------------------------------------------------------------------
-- Q1 — A customer's order history, most recent first.
-- Partition = customer; clustered by time DESC so "newest first" is the
-- natural read order with no sorting. Carries enough order summary to render
-- a history list without a second lookup.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS orders_by_customer (
    customer_id    uuid,
    order_ts       timestamp,
    order_id       uuid,
    store_id       uuid,
    status         text,
    total_amount   decimal,
    payment_method text,
    PRIMARY KEY ((customer_id), order_ts, order_id)
) WITH CLUSTERING ORDER BY (order_ts DESC, order_id DESC);

-- ----------------------------------------------------------------------------
-- Q2 — All line items for a given order.
-- Partition = order; ~3 rows each. unit_price/product_name duplicated so the
-- receipt renders without joining products.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS order_items_by_order (
    order_id     uuid,
    product_id   uuid,
    product_name text,
    quantity     int,
    unit_price   decimal,
    PRIMARY KEY ((order_id), product_id)
);

-- ----------------------------------------------------------------------------
-- Q5 — All orders at a given store on a given day, newest first.
-- Partition = (store_id, order_day): the day bucket keeps the partition
-- bounded (~1,200 rows/store/day) and is part of the query predicate anyway.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS orders_by_store_day (
    store_id       uuid,
    order_day      date,
    order_ts       timestamp,
    order_id       uuid,
    customer_id    uuid,
    employee_id    uuid,
    status         text,
    total_amount   decimal,
    payment_method text,
    PRIMARY KEY ((store_id, order_day), order_ts, order_id)
) WITH CLUSTERING ORDER BY (order_ts DESC, order_id DESC);

-- ----------------------------------------------------------------------------
-- Q6 — Top-selling products for a store in a given month (aggregate).
-- Counter table: increment units_sold per line item at order time. Partition
-- = (store_id, year_month) holds <= ~300 rows (one per SKU); the app reads
-- the partition and ranks client-side. year_month is text 'YYYY-MM'.
-- Product display names come from a small (~300 SKU) cached lookup, since a
-- counter table cannot hold non-counter columns.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS product_sales_by_store_month (
    store_id    uuid,
    year_month  text,
    product_id  uuid,
    units_sold  counter,
    PRIMARY KEY ((store_id, year_month), product_id)
);

-- ----------------------------------------------------------------------------
-- Q7 — All reviews for a product, newest first.
-- Hot path: popular drinks attract hundreds of thousands of reviews, so a
-- plain (product_id) partition grows UNBOUNDED. Bucket by month
-- (product_id, year_month) to cap partition size; the app reads recent
-- buckets and walks back as needed. year_month is text 'YYYY-MM'.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS reviews_by_product (
    product_id  uuid,
    year_month  text,
    review_ts   timestamp,
    review_id   uuid,
    customer_id uuid,
    rating      int,
    comment     text,
    PRIMARY KEY ((product_id, year_month), review_ts, review_id)
) WITH CLUSTERING ORDER BY (review_ts DESC, review_id DESC);
