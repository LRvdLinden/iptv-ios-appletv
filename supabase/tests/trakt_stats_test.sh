#!/usr/bin/env bash
# Unittests van de Trakt-diagnose (tabel trakt_sync_stats, bingr_trakt_count / bingr_trakt_stats) en van de sandbox-installatie
# (bingr_sandbox_install mag een gelijktijdig toegekende Lifetime nooit terugzetten naar 3 dagen). Blokken uit supabase/schema.sql
# in een lege, tijdelijke database met de nabootsing van Supabase (lifetime_stub.sql), twee keer (herhaalbaar).
# Draaien: su postgres -c "cd <repo> && bash supabase/tests/trakt_stats_test.sh"
set -euo pipefail
cd "$(dirname "$0")/../.."
db="bingr_traktstats_$$"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
psql -X -q -v ON_ERROR_STOP=1 -d postgres -c "create database $db" >/dev/null
trap 'psql -X -q -d postgres -c "drop database if exists $db" >/dev/null 2>&1 || true' EXIT
blocks=$(mktemp)
for name in insights-bin billing lifetime premium no-plan trakt-stats; do
  awk -v n="$name" '$0 == "-- >>> unittest " n {on=1} on {print} $0 == "-- <<< unittest " n {on=0}' supabase/schema.sql >> "$blocks"
  grep -q -- "-- <<< unittest $name" "$blocks" || { echo "blok unittest $name niet gevonden in supabase/schema.sql"; exit 1; }
done
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f supabase/tests/lifetime_stub.sql
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f "$blocks"
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f "$blocks"
rm -f "$blocks"
psql -X -q -v ON_ERROR_STOP=1 -o /dev/null -d "$db" -f supabase/tests/trakt_stats_test.sql

# Race: sessie B legt (nog niet gecommit) een echte Lifetime vast terwijl sessie A bingr_sandbox_install doet. A leest de rij nog niet,
# schrijft pas na de commit van B en mag die Lifetime dan nooit terugzetten naar 3 dagen.
uid=00000000-0000-4000-8000-000000000d01
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -c "insert into auth.users (id, email, created_at, email_confirmed_at, raw_user_meta_data) values ('$uid', 'r1@example.invalid', now() - interval '5 hours', now(), '{}')"
psql -X -q -v ON_ERROR_STOP=1 -d "$db" -c "begin; insert into public.account_plans (user_id, plan, source, granted_by, note) values ('$uid', 'lifetime', 'admin', 'beheer', 'cadeau'); select pg_sleep(2); commit;" >/dev/null &
sleep 0.7
res=$(psql -X -At -v ON_ERROR_STOP=1 -d "$db" -c "select coalesce(public.bingr_sandbox_install('$uid')::text, 'null')")
wait
[ "$res" = "null" ] || { echo "MISLUKT: race: bingr_sandbox_install gaf $res"; exit 1; }
row=$(psql -X -At -d "$db" -c "select plan || '/' || source || '/' || coalesce(premium_until::text, 'blijvend') || '/' || sandbox from public.account_plans where user_id = '$uid'")
[ "$row" = "lifetime/admin/blijvend/false" ] || { echo "MISLUKT: race: de gelijktijdige Lifetime is aangepast: $row"; exit 1; }
echo "Trakt-diagnose en sandbox-installatie: alle unittests geslaagd"
