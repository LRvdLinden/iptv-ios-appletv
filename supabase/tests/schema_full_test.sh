#!/usr/bin/env bash
# Schema-controle zonder productie (build 235): laadt heel supabase/schema.sql twee keer (herhaalbaar) in een lege, tijdelijke
# database met een nabootsing van Supabase (full_stub.sql) en eist dat er geen enkele fout optreedt (ON_ERROR_STOP). Daarna
# draaien de SQL-tests uit de argumenten (bv. supabase/tests/backend235_test.sql) op dat schema.
# check_function_bodies = off: een SQL-functie mag naar een tabel verwijzen die verderop in het bestand staat (zo is het
# bestand gegroeid; op een bestaande database maakt dat niet uit). Nodig: psql en een Postgres (14+); PG*-variabelen.
set -euo pipefail
cd "$(dirname "$0")/../.."
db="bingr_schemafull_$$"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
psql -X -q -v ON_ERROR_STOP=1 -d postgres -c "create database $db" >/dev/null
trap 'psql -X -q -d postgres -c "drop database if exists $db" >/dev/null 2>&1 || true' EXIT
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f supabase/tests/full_stub.sql
for run in 1 2; do
  PGOPTIONS="$PGOPTIONS -c check_function_bodies=off" psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f supabase/schema.sql >/dev/null
  echo "schema.sql geladen (run $run): geen fouten"
done
# genummerde migraties (destructieve wijzigingen, supabase/migrations/README.md): nummering controleren en in volgorde draaien
# (de nummering wordt in de workflow apart gecontroleerd door de runner-gebruiker; de postgres-gebruiker kan de map niet lezen)
if python3 -c 'import os,sys; os.listdir("supabase/migrations")' 2>/dev/null; then python3 - --check < supabase/migrations/run.py; else echo "migratienummering: apart gecontroleerd"; fi
for m in supabase/migrations/[0-9][0-9][0-9][0-9]_*.sql; do
  [ -e "$m" ] || continue
  { echo "begin;"; cat "$m"; echo "commit;"; } | psql -X -q -v ON_ERROR_STOP=1 -d "$db" >/dev/null
  echo "$m: uitgevoerd"
done
for t in "$@"; do
  psql -X -q -v ON_ERROR_STOP=1 -o /dev/null -d "$db" -f "$t"
  echo "$t: alle controles geslaagd"
done
