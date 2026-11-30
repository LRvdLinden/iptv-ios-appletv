-- Unittests van de Trakt-diagnose en van bingr_sandbox_install (race). Alleen testadressen (example.invalid).
create function pg_temp.ok(c boolean, msg text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'MISLUKT: %', msg; end if;
end $$;

-- ---------------- tellers ----------------
select public.bingr_trakt_count('tvos', 'conn_kept_token');
select public.bingr_trakt_count('tvos', 'conn_kept_token', 2);
select public.bingr_trakt_count('ios', 'refresh_invalid_grant');
select public.bingr_trakt_count(null, 'config_trakt_denied');
select public.bingr_trakt_count('tvos', 'Geen Geldige Soort; drop table x');   -- ongeldige soort: genegeerd
select public.bingr_trakt_count('tvos', null);
select public.bingr_trakt_count('tvos', 'conn_put', 9999);                      -- begrensd op 50 per melding
select pg_temp.ok((select n from public.trakt_sync_stats where platform = 'tvos' and kind = 'conn_kept_token') = 3, 'teller telt op');
select pg_temp.ok((select n from public.trakt_sync_stats where platform = 'tvos' and kind = 'conn_put') = 50, 'n begrensd op 50');
select pg_temp.ok((select platform from public.trakt_sync_stats where kind = 'config_trakt_denied') = 'unknown', 'leeg platform = unknown');
select pg_temp.ok((select count(*) from public.trakt_sync_stats) = 4, 'ongeldige soorten komen er niet in');
insert into public.trakt_sync_stats (day, platform, kind, n) values ((now() at time zone 'utc')::date - 40, 'ios', 'oud', 7);
select pg_temp.ok((select sum(n) from public.bingr_trakt_stats(14) where kind = 'oud') is null, 'stats: oude dag valt buiten 14 dagen');
select pg_temp.ok((select sum(n) from public.bingr_trakt_stats(90) where kind = 'oud') = 7, 'stats: binnen 90 dagen wel');
select pg_temp.ok((select n from public.bingr_trakt_stats(1) where kind = 'refresh_invalid_grant' and platform = 'ios') = 1, 'stats: vandaag');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.bingr_trakt_count(text, text, int)', 'execute')
  and not has_function_privilege('anon', 'public.bingr_trakt_stats(int)', 'execute')
  and has_function_privilege('service_role', 'public.bingr_trakt_stats(int)', 'execute'), 'tellers: alleen service role');
select pg_temp.ok(not has_table_privilege('authenticated', 'public.trakt_sync_stats', 'select'), 'tabel: geen leesrechten voor gebruikers');

-- ---------------- sandbox-installatie zonder race (de race zelf staat in trakt_stats_test.sh: twee sessies) ----------------
insert into auth.users (id, email, created_at, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-4000-8000-000000000d02', 'r2@example.invalid', now() - interval '5 hours', now(), '{}');
select pg_temp.ok(public.bingr_sandbox_install('00000000-0000-4000-8000-000000000d02') is not null, 'gewone sandbox-installatie geeft een einde terug');
select pg_temp.ok((select plan = 'lifetime' and sandbox and premium_until > now() + interval '2 days' from public.account_plans where user_id = '00000000-0000-4000-8000-000000000d02'),
  'gewone sandbox-installatie werkt nog');
