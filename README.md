# StarHarbour — Cassandra Data Model

A query-first Cassandra schema for the BeanFlow coffee chain, redesigned from a
normalized PostgreSQL schema. The brief is a data-modeling exercise: the
deliverables are the **schema** and the **design rationale**, runnable against a
local 3-node Cassandra 5.0 cluster.

## Deliverables

| File | What it is |
|------|------------|
| [`schema.cql`](schema.cql) | All `CREATE TABLE` statements + `CREATE KEYSPACE`, each commented with the query (Q1–Q7) it serves. |
| [`DESIGN.md`](DESIGN.md) | Design rationale: query→predicate mapping, partition-size analysis, denormalization, alternate key / aggregates / many-to-many decisions, and the write fan-out for a new order. |

## The design in one paragraph

There are seven application queries (Q1–Q7) and seven tables — one per query.
Each table's partition key is exactly what its query filters on, and clustering
columns provide the required ordering, so every read hits a single partition with
no joins and no `ALLOW FILTERING`. Data is duplicated where two queries need the
same fields (customer profile by id *and* by email; order summaries in both the
customer and store views). The one partition that would grow without bound —
reviews for a popular product — is bucketed by month. The "top sellers" aggregate
is maintained incrementally with a counter table. Full reasoning is in
[`DESIGN.md`](DESIGN.md).

## How to run

Prerequisites: Docker + Docker Compose.

```bash
# 1. Start the 3-node cluster (wait until all nodes are healthy — ~2–3 min)
docker compose up -d

# Watch the nodes come up; all three should read "UN" (Up/Normal)
docker exec cassandra-1 nodetool status

# 2. Apply the schema
./apply-schema.sh
```

`apply-schema.sh` runs `cqlsh` *inside* the `cassandra-1` container, so there's
nothing to install locally.

### Poke at it

```bash
# Open an interactive shell
docker exec -it cassandra-1 cqlsh

# Inside cqlsh:
USE starharbour;
DESCRIBE TABLES;
DESCRIBE TABLE orders_by_customer;
```

### Tear down

```bash
docker compose down        # stop the cluster
docker compose down -v      # ...and delete the data volumes
```

## Project structure

```
.
├── docker-compose.yaml   # 3-node Cassandra 5.0 cluster (RF=3, datacenter1)
├── schema.cql            # Deliverable 1 — keyspace + 7 query tables
├── DESIGN.md             # Deliverable 2 — design rationale & analysis
├── apply-schema.sh       # Loads schema.cql into the running cluster via cqlsh
└── README.md             # This file
```

## Notes

- **Replication factor 3** on a 3-node cluster: every partition is on every node,
  so the cluster survives one node down and serves `LOCAL_QUORUM` reads/writes.
- The schema is intentionally minimal — no application code or drivers, because
  the assignment asks for the data model, not a service. The tables are ready for
  any Cassandra client (Java, Python, Go, …) to use as-is.
