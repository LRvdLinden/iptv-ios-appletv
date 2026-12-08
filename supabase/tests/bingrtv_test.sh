#!/usr/bin/env bash
# Unittests van build 226 (BingrTV): het blok "unittest bingrtv" uit supabase/schema.sql in een lege, tijdelijke database met de
# nabootsing van Supabase (rollen uit lifetime_stub.sql), twee keer (herhaalbaar), daarna bingrtv_test.sql.
# Nodig: psql en een Postgres (14+); verbinding via de PG*-omgevingsvariabelen.
set -euo pipefail
cd "$(dirname "$0")/../.."
db="bingr_bingrtvtest_$$"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
psql -X -q -v ON_ERROR_STOP=1 -d postgres -c "create database $db" >/dev/null
trap 'psql -X -q -d postgres -c "drop database if exists $db" >/dev/null 2>&1 || true' EXIT
blocks=$(mktemp)
awk '$0 == "-- >>> unittest bingrtv" {on=1} on {print} $0 == "-- <<< unittest bingrtv" {on=0}' supabase/schema.sql > "$blocks"
grep -q -- "-- <<< unittest bingrtv" "$blocks" || { echo "blok unittest bingrtv niet gevonden in supabase/schema.sql"; exit 1; }
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f supabase/tests/lifetime_stub.sql
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f "$blocks"
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f "$blocks"
rm -f "$blocks"
psql -X -q -v ON_ERROR_STOP=1 -o /dev/null -d "$db" -f supabase/tests/bingrtv_test.sql
echo "build 226 (BingrTV): alle unittests geslaagd"
