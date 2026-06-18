# StarHarbour — Cassandra Design Rationale (Deliverable 2)

Relational → Cassandra redesign for the BeanFlow coffee chain. The relational
schema is the *input*; in Cassandra we model around the **queries**, duplicate
data instead of joining, and keep every partition bounded.

Scale assumptions used throughout (from §2 of the brief):

| Entity        | Scale |
|---------------|-------|
| Stores        | ~1,500 |
| Active SKUs   | ~300 |
| Customers     | ~8,000,000 |
| Orders        | ~1,200 / store / day → ~1.8M / day cluster-wide |
| Line items    | ~3 / order |
| Reviews       | long tail; a few SKUs reach hundreds of thousands |

---

## 1. Query → table → predicate mapping

Each access pattern gets its own table. The partition key is exactly what the
query filters on; the clustering columns give the required ordering for free.

| Query | Need | Table | Partition key | Clustering (order) |
|-------|------|-------|---------------|--------------------|
| Q1 | Customer order history, newest first | `orders_by_customer` | `(customer_id)` | `order_ts DESC, order_id DESC` |
| Q2 | Line items for an order | `order_items_by_order` | `(order_id)` | `product_id` |
| Q3 | Customer profile by id | `customers_by_id` | `(customer_id)` | — |
| Q4 | Customer profile by email (login) | `customers_by_email` | `(email)` | — |
| Q5 | Orders at a store on a day, newest first | `orders_by_store_day` | `(store_id, order_day)` | `order_ts DESC, order_id DESC` |
| Q6 | Top-selling products / store / month | `product_sales_by_store_month` | `(store_id, year_month)` | `product_id` |
| Q7 | Reviews for a product, newest first | `reviews_by_product` | `(product_id, year_month)` | `review_ts DESC, review_id DESC` |

Every query is a single-partition read — no `ALLOW FILTERING`, no scatter-gather,
no client-side join on the hot path.

---

## 2. Partition-size analysis

Rule of thumb: keep partitions well under ~100 MB and ~100,000 rows.

| Table | Rows per partition | Bounded? | Notes |
|-------|--------------------|----------|-------|
| `customers_by_id` | 1 | ✅ | one profile per partition |
| `customers_by_email` | 1 | ✅ | one profile per partition |
| `orders_by_customer` | avg ~0.2 orders/customer/day ⇒ ~800 over 10 yrs; heavy users a few thousand | ✅ | comfortably under 100k. If a B2B/franchise account ever orders in bulk daily, bucket by year. |
| `order_items_by_order` | ~3 | ✅ | tiny |
| `orders_by_store_day` | ~1,200 (one store, one day) | ✅ | the day is already in the key, so it self-buckets |
| `product_sales_by_store_month` | ≤ ~300 (one row per SKU) | ✅ | capped by the active-SKU count |
| `reviews_by_product` | **hundreds of thousands without a bucket** | ⚠️ → ✅ | **redesigned**: see below |

**Flagged & redesigned — `reviews_by_product`.** A naïve `(product_id)` partition
is unbounded: a single popular drink can collect 100k+ reviews over its life,
blowing the 100k-row / 100 MB guideline. We **bucket by month**
`(product_id, year_month)`. Even a viral SKU with thousands of reviews per month
stays well within limits, and "newest first" is served by reading the current
bucket and walking back month by month until the page is filled.

---

## 3. Denormalization & duplicated columns

Cassandra has no joins, so we copy the columns a query needs into the table that
serves it:

- **Customer profile** lives in both `customers_by_id` and `customers_by_email`
  (Q3/Q4). Duplicated so login-by-email and lookup-by-id are each a single read.
- **Order summary** (`store_id`, `status`, `total_amount`, `payment_method`) is
  copied into `orders_by_customer` and `orders_by_store_day` so a history/list
  view renders without fetching each order.
- **`product_name` + `unit_price`** are copied into `order_items_by_order` so a
  receipt renders without a products join. Price is captured at sale time
  (point-in-time correctness, not the current catalog price).

Trade-off accepted: a profile or product-name change must be written to every
copy. This is the standard Cassandra bargain — cheap, redundant writes in
exchange for fast, single-partition reads — and the workload is read-dominated.

### Alternate key (Q3 vs Q4)
There is no efficient unique secondary index on the login path, so the
`email → profile` lookup gets its **own table** (`customers_by_email`) keyed on
email. `customer_id` is the system of record; email uniqueness is enforced by the
application at signup (e.g. an `IF NOT EXISTS` insert into `customers_by_email`).

### Aggregates (Q6)
"Top-selling" is a running aggregate, so we maintain it incrementally with a
**counter table** (`product_sales_by_store_month`) instead of scanning orders at
read time. Each line item increments `units_sold` for its `(store, month, product)`.
With ≤300 SKUs the monthly partition is tiny, so the app reads the whole
partition and ranks the ~300 rows client-side. (A counter table can't hold
non-counter columns, so product display names come from a small cached SKU
lookup — only ~300 rows.)

### Many-to-many
`product_supplier` and `inventory` are operational/back-office relations and are
**not in the Q1–Q7 contract**, so no read-path table is built for them. If
needed they map cleanly to query tables — e.g. `suppliers_by_product
((product_id), supplier_id)` and `inventory_by_store ((store_id), product_id)` —
the same query-first pattern.

---

## 4. Write fan-out for a new order

Creating one order is a multi-table write (a logged `BATCH` keeps the order +
its items atomic where it matters):

1. `orders_by_customer` — 1 insert (history, Q1)
2. `orders_by_store_day` — 1 insert (store day list, Q5)
3. `order_items_by_order` — N inserts, one per line item (~3) (Q2)
4. `product_sales_by_store_month` — N counter updates, one per line item (Q6)

So a typical 3-item order ⇒ **2 + 3 + 3 = ~8 writes**. Counter updates (step 4)
are *not* part of the logged batch — counters can't be batched atomically with
regular writes — they're issued separately and are idempotent-by-design for our
purposes.

### How updates are handled (application perspective)
- **Customer profile change** → write **both** `customers_by_id` and
  `customers_by_email`. If the email itself changes, delete the old
  `customers_by_email` row and insert the new one.
- **Loyalty points / tier** → update `customers_by_id` (and `customers_by_email`
  if the tier is shown at login).
- **Order status change** (e.g. `PENDING → COMPLETED`) → update the matching row
  in **both** `orders_by_customer` and `orders_by_store_day` (same `order_id`,
  same clustering values, so it's an in-place upsert).
- **New review** → 1 insert into `reviews_by_product` for the current
  `(product_id, year_month)` bucket.

Reads use `LOCAL_QUORUM`; writes use `LOCAL_QUORUM` on the order/profile path so
a single node failure never blocks the register or login.
