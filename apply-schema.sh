#!/usr/bin/env bash
# Apply schema.cql to the running cluster. No dependencies beyond Docker —
# runs cqlsh inside the cassandra-1 container against its own node.
set -euo pipefail

cd "$(dirname "$0")"

echo "Applying schema.cql to cassandra-1 ..."
docker exec -i cassandra-1 cqlsh -e "$(cat schema.cql)"

echo "Done. Tables in keyspace 'starharbour':"
docker exec -i cassandra-1 cqlsh -e "USE starharbour; DESCRIBE TABLES;"
