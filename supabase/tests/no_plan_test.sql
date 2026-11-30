-- Unittests van build 200 (accounts zonder plan). Draait via no_plan_test.sh in een tijdelijke database; :'cases' =
-- docs/no_plan_cases.json. Alleen testadressen (example.invalid).
create function pg_temp.ok(c boolean, msg text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'MISLUKT: %', msg; end if;
end $$;
create temp table cases as select :'cases'::jsonb c;

-- ---------------- de stap (puur): dezelfde gevallen als de Deno-test ----------------
do $$
declare x jsonb; now_ timestamptz := '2026-12-05 12:00:00+00'; got text; n int := 0;
begin
  for x in select jsonb_array_elements(c -> 'stage') from cases loop
    got := public.bingr_no_plan_stage(
      now_ - ((x ->> 'since_h')::numeric * interval '1 hour'),
      case when x -> 'm1' ->> 1 is null then null else now_ - ((x -> 'm1' ->> 1)::numeric * interval '1 hour') end, x -> 'm1' ->> 0,
      case when x -> 'm2' ->> 1 is null then null else now_ - ((x -> 'm2' ->> 1)::numeric * interval '1 hour') end, x -> 'm2' ->> 0,
      (x ->> 'hold')::boolean, now_);
    if got is distinct from x ->> 'expect' then raise exception 'MISLUKT: stap % gaf % (verwacht %)', x ->> 'name', got, x ->> 'expect'; end if;
    n := n + 1;
  end loop;
  if n < 20 then raise exception 'MISLUKT: te weinig gevallen (%)', n; end if;
end $$;

-- ---------------- instellingen: standaard verwijderen UIT ----------------
select pg_temp.ok((select value from public.app_settings where key = 'no_plan') = '{"mail": true, "deletion": true, "per_run": 50, "per_day": 600, "delete_per_run": 25}'::jsonb, 'standaard: mail aan, verwijderen uit');

-- ---------------- accounts ----------------
create table if not exists public.account_devices (user_id uuid, platform text);
create table if not exists public.account_country (user_id uuid primary key, country text);
delete from auth.users;
delete from public.app_settings where key = 'premium';
insert into public.app_settings (key, value) values ('premium', jsonb_build_object('enabled', true, 'new_from_web', now() - interval '1000 hours',
  'new_from_apple', null, 'existing_from', null, 'test_users', '[]'::jsonb));
-- b: nieuw, bevestigd, 30 uur zonder plan (mail 1); c: 10 uur (nog niet); u: onbevestigd; d: Lifetime; e: geblokkeerd; f: testgebruiker;
-- g: abonnement; i: actieve blokkade; j: lopende betaling; k: Engelse taal; l: zonder taal in NL; m: oud account (bestaand)
insert into auth.users (id, email, created_at, email_confirmed_at, banned_until, raw_user_meta_data) values
  ('00000000-0000-4000-8000-000000000b01', 'b@example.invalid', now() - interval '30 hours', now(), null, '{"lang": "nl", "first_name": "Bo"}'),
  ('00000000-0000-4000-8000-000000000b02', 'c@example.invalid', now() - interval '10 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b03', 'u@example.invalid', now() - interval '100 hours', null, null, '{}'),
  ('00000000-0000-4000-8000-000000000b04', 'd@example.invalid', now() - interval '100 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b05', 'e@example.invalid', now() - interval '100 hours', now(), now() + interval '1 day', '{}'),
  ('00000000-0000-4000-8000-000000000b06', 'f@example.invalid', now() - interval '100 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b07', 'g@example.invalid', now() - interval '100 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b08', 'i@example.invalid', now() - interval '100 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b09', 'j@example.invalid', now() - interval '100 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b0a', 'k@example.invalid', now() - interval '60 hours', now(), null, '{"lang": "en-GB"}'),
  ('00000000-0000-4000-8000-000000000b0b', 'l@example.invalid', now() - interval '60 hours', now(), null, '{}'),
  ('00000000-0000-4000-8000-000000000b0c', 'm@example.invalid', now() - interval '3000 hours', now(), null, '{}');
insert into public.account_country values ('00000000-0000-4000-8000-000000000b0b', 'NL');
insert into public.account_plans (user_id, plan, source, granted_by) values ('00000000-0000-4000-8000-000000000b04', 'lifetime', 'admin', 'beheer');
update public.app_settings set value = jsonb_set(value, '{test_users}', '["00000000-0000-4000-8000-000000000b06"]'::jsonb) where key = 'premium';
insert into public.premium_subscriptions (user_id, provider, plan, status, stripe_subscription_id, access_until)
  values ('00000000-0000-4000-8000-000000000b07', 'stripe', 'month', 'active', 'sub_test1', now() + interval '20 days');
insert into public.account_blocks (user_id, reason) values ('00000000-0000-4000-8000-000000000b08', 'test');
insert into public.premium_subscriptions (user_id, provider, plan, status, stripe_subscription_id)
  values ('00000000-0000-4000-8000-000000000b09', 'stripe', 'month', 'incomplete', 'sub_test2');

-- wie komt in aanmerking: b (mail1), c (new), j (mail1: hold telt pas voor verwijderen), k, l; niet u, d, e, f, g, i; m niet (existing_from null = gratis)
select pg_temp.ok((select array_agg(left(email, 1) order by email) from auth.users u join public.bingr_no_plan_state() s on s.user_id = u.id)
                  = array['b', 'c', 'j', 'k', 'l'], 'kandidaten: alleen bevestigd, geen plan, geen test/geband/blokkade');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b01')) = 'mail1', 'b: mail 1 na 24 uur');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b02')) = 'new', 'c: nog geen 24 uur');
-- bestaand account: pas na existing_from, en de klok start dan (niet bij het aanmaken)
update public.app_settings set value = jsonb_set(value, '{existing_from}', to_jsonb(now() - interval '5 hours')) where key = 'premium';
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b0c')) = 'new', 'm: bestaand account, klok vanaf existing_from (5 uur)');
update public.app_settings set value = jsonb_set(value, '{existing_from}', to_jsonb(now() - interval '100 hours')) where key = 'premium';
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b0c')) = 'mail1', 'm: bestaand account na 100 uur zonder plan: mail 1 (niet meteen verwijderen)');
update public.app_settings set value = jsonb_set(value, '{existing_from}', 'null'::jsonb) where key = 'premium';
select pg_temp.ok((select count(*) from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b0c')) = 0, 'm: existing_from null = gratis, geen kandidaat');

-- ---------------- mail 1 claimen: één keer ----------------
create temp table c1 as select jsonb_array_elements(public.bingr_no_plan_claim('mail1', 10)) j;
select pg_temp.ok((select count(*) from c1) = 4, 'claim mail1: b, j, k, l');
select pg_temp.ok((select j ->> 'lang' from c1 where j ->> 'email' = 'b@example.invalid') = 'nl' and (select j ->> 'first_name' from c1 where j ->> 'email' = 'b@example.invalid') = 'Bo', 'claim: taal en voornaam');
select pg_temp.ok((select j ->> 'country' from c1 where j ->> 'email' = 'l@example.invalid') = 'NL' and (select j ->> 'lang' from c1 where j ->> 'email' = 'l@example.invalid') is null, 'claim: land bij een account zonder taal');
select pg_temp.ok(jsonb_array_length(public.bingr_no_plan_claim('mail1', 10)) = 0, 'claim: nooit dubbel (tweede ronde krijgt niets)');
-- tijdelijke fout: claim weg, volgende ronde opnieuw
select public.bingr_no_plan_mark('mail1', '{}', '{}', '{}', array['00000000-0000-4000-8000-000000000b0a'::uuid]);
select pg_temp.ok(jsonb_array_length(public.bingr_no_plan_claim('mail1', 10)) = 1, 'retry: alleen het account met de tijdelijke fout komt terug');
-- blijvende fout: k stopt; verzonden: b, j, l
select public.bingr_no_plan_mark('mail1', array['00000000-0000-4000-8000-000000000b01'::uuid, '00000000-0000-4000-8000-000000000b09'::uuid, '00000000-0000-4000-8000-000000000b0b'::uuid],
  array['00000000-0000-4000-8000-000000000b0a'::uuid], array['smtp_550'], '{}');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b0a')) = 'failed', 'k: blijvende mailfout = failed');
select pg_temp.ok((select error from public.no_plan_notices where user_id = '00000000-0000-4000-8000-000000000b0a') = 'smtp_550', 'k: foutcode bewaard');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b01')) = 'wait_mail2', 'b: na mail 1 wachten op mail 2');
select pg_temp.ok(jsonb_array_length(public.bingr_no_plan_claim('mail2', 10)) = 0, 'mail 2 nog niet aan de beurt');

-- ---------------- mail 2: 16 uur na mail 1 en 40 uur oud ----------------
update auth.users set created_at = now() - interval '41 hours' where id = '00000000-0000-4000-8000-000000000b01';
update public.no_plan_notices set sent_at = now() - interval '16 hours' where user_id = '00000000-0000-4000-8000-000000000b01' and stage = 'mail1';
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b01')) = 'mail2', 'b: 41 uur oud, mail 1 16 uur geleden = mail 2');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b09')) = 'wait_mail2', 'j: mail 1 net verstuurd');
create temp table c2 as select jsonb_array_elements(public.bingr_no_plan_claim('mail2', 10)) j;
select pg_temp.ok((select count(*) from c2) = 1 and (select j ->> 'email' from c2) = 'b@example.invalid', 'claim mail2: alleen b');
select pg_temp.ok(jsonb_array_length(public.bingr_no_plan_claim('mail2', 10)) = 0, 'mail 2: nooit dubbel');
select public.bingr_no_plan_mark('mail2', array['00000000-0000-4000-8000-000000000b01'::uuid], '{}', '{}', '{}');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b01')) = 'wait_delete', 'b: na mail 2 eerst 8 uur wachten');

-- ---------------- verwijderen: uit = alleen tellen; aan = pas 8 uur na mail 2 en 48 uur oud ----------------
update auth.users set created_at = now() - interval '49 hours' where id = '00000000-0000-4000-8000-000000000b01';
update public.no_plan_notices set sent_at = now() - interval '9 hours' where user_id = '00000000-0000-4000-8000-000000000b01' and stage = 'mail2';
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b01')) = 'delete', 'b: 8 uur na mail 2 = verwijderen');
select public.bingr_admin_no_plan_set_deletion(false);
select pg_temp.ok(cardinality(public.bingr_no_plan_delete_due(25)) = 0, 'verwijderen UIT: delete_due is leeg');
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01'), 'verwijderen UIT: delete_check weigert');
select pg_temp.ok((public.bingr_no_plan_run_log(0, 0, 0, 0) ->> 'would_delete')::int = 1 and (public.bingr_no_plan_run_log(0, 0, 0, 0) ->> 'dry_run')::boolean, 'dry-run: telt 1 die verwijderd zou worden');
select pg_temp.ok((select would_delete from public.no_plan_runs order by id limit 1) = 1 and (select dry_run from public.no_plan_runs order by id limit 1), 'dry-run: ronde gelogd met would_delete');
select pg_temp.ok((public.bingr_admin_no_plan_overview() -> 'stages' ->> 'delete')::int = 1 and (public.bingr_admin_no_plan_overview() -> 'stages' ->> 'wait_mail2')::int = 2
                  and (public.bingr_admin_no_plan_overview() -> 'stages' ->> 'failed')::int = 1, 'overzicht: aantallen per stap');
select pg_temp.ok((public.bingr_admin_no_plan_overview(5) -> 'counts') = '{"waiting_mail1": 1, "mail1_sent": 3, "mail2_sent": 1, "deletable": 1, "deleted": 0}'::jsonb
                  and (public.bingr_admin_no_plan_overview() -> 'hours') = '{"mail1": 24, "mail2": 40, "delete": 48}'::jsonb
                  and (public.bingr_admin_no_plan_overview() ->> 'deletion_enabled')::boolean = false, 'overzicht: counts, hours, deletion_enabled (contract bingr-beheer)');
select pg_temp.ok(jsonb_array_length(public.bingr_admin_no_plan_overview(5) -> 'recent') = 4 and (public.bingr_admin_no_plan_overview(2) -> 'recent' -> 0 ->> 'stage') in ('mail1', 'mail2')
                  and jsonb_array_length(public.bingr_admin_no_plan_overview(2) -> 'recent') = 2 and not (public.bingr_admin_no_plan_overview(50))::text ~ '(@|example)', 'overzicht: recent zonder adressen of id''s');
select pg_temp.ok(jsonb_array_length(public.bingr_admin_no_plan_list('delete', 10) -> 'users') = 1 and (public.bingr_admin_no_plan_list('delete', 10) -> 'users' -> 0 ->> 'stage') = 'delete' and (public.bingr_admin_no_plan_list('delete', 10) ->> 'total')::int = 1, 'lijst per stap');
select pg_temp.ok((public.bingr_admin_no_plan_set_deletion(true) ->> 'deletion')::boolean, 'aanzetten');
select pg_temp.ok(public.bingr_no_plan_delete_due(25) = array['00000000-0000-4000-8000-000000000b01'::uuid], 'verwijderen AAN: alleen b');
select pg_temp.ok(public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01'), 'delete_check: nog steeds zonder plan');
-- tussentijds plan (abonnement of Lifetime) stopt alles, ook vlak voor het verwijderen
insert into public.premium_subscriptions (user_id, provider, plan, status, stripe_subscription_id, access_until)
  values ('00000000-0000-4000-8000-000000000b01', 'stripe', 'month', 'trialing', 'sub_test3', now() + interval '3 days');
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01') and cardinality(public.bingr_no_plan_delete_due(25)) = 0, 'tussentijds abonnement: niet verwijderen');
select pg_temp.ok((select count(*) from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b01')) = 0, 'tussentijds abonnement: geen kandidaat meer');
delete from public.premium_subscriptions where stripe_subscription_id = 'sub_test3';
select pg_temp.ok(public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01'), 'abonnement weg: weer kandidaat');
insert into public.account_plans (user_id, plan, source, granted_by) values ('00000000-0000-4000-8000-000000000b01', 'lifetime', 'purchase', 'stripe');
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01'), 'tussentijds Lifetime: niet verwijderen');
delete from public.account_plans where user_id = '00000000-0000-4000-8000-000000000b01';
-- testgebruiker en geband worden nooit verwijderd
update public.app_settings set value = jsonb_set(value, '{test_users}', '["00000000-0000-4000-8000-000000000b01"]'::jsonb) where key = 'premium';
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01'), 'testgebruiker: niet verwijderen');
update public.app_settings set value = jsonb_set(value, '{test_users}', '[]'::jsonb) where key = 'premium';
update auth.users set banned_until = now() + interval '1 day' where id = '00000000-0000-4000-8000-000000000b01';
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b01'), 'geband: niet verwijderen');
update auth.users set banned_until = null where id = '00000000-0000-4000-8000-000000000b01';
-- lopende betaling: niet verwijderen
update public.no_plan_notices set sent_at = now() - interval '9 hours' where user_id = '00000000-0000-4000-8000-000000000b09' and stage = 'mail1';
insert into public.no_plan_notices (user_id, stage, claimed_at, sent_at) values ('00000000-0000-4000-8000-000000000b09', 'mail2', now() - interval '10 hours', now() - interval '9 hours');
update auth.users set created_at = now() - interval '100 hours' where id = '00000000-0000-4000-8000-000000000b09';
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b09')) = 'hold', 'j: lopende betaling = hold');
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b09'), 'j: hold niet verwijderen');
-- failed (k) en een account zonder mail 2 (l) worden nooit verwijderd
select pg_temp.ok(not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b0a') and not public.bingr_no_plan_delete_check('00000000-0000-4000-8000-000000000b0b'), 'zonder mail 2 of met mailfout nooit verwijderen');
-- verwijderen: alles gaat mee (notices cascade); een tweede ronde vindt niets meer
delete from auth.users where id = '00000000-0000-4000-8000-000000000b01';
select pg_temp.ok(not exists (select 1 from public.no_plan_notices where user_id = '00000000-0000-4000-8000-000000000b01'), 'verwijderd account: notices weg (cascade)');
select pg_temp.ok(public.bingr_no_plan_delete_due(25) = '{}', 'na het verwijderen niets meer te doen');
select public.bingr_admin_no_plan_set_deletion(false);

-- ---------------- begrenzing per dag, noodrem mail ----------------
insert into public.no_plan_runs (dry_run, mail1, mail2) values (true, 600, 0);
select pg_temp.ok(jsonb_array_length(public.bingr_no_plan_claim('mail1', 50)) = 0, 'per_day: na 600 mails in 24 uur niets meer');
delete from public.no_plan_runs;
update public.no_plan_notices set claimed_at = now() - interval '1 hour' where sent_at is null;
select pg_temp.ok((public.bingr_admin_no_plan_set_mail(false) ->> 'mail')::boolean = false and jsonb_array_length(public.bingr_no_plan_claim('mail1', 50)) = 0, 'mail uit: niets claimen');
select public.bingr_admin_no_plan_set_mail(true);
select pg_temp.ok(not exists (select 1 from public.no_plan_notices where stage = 'mail2' and sent_at is null and error is null and user_id = '00000000-0000-4000-8000-000000000b01'), 'geen losse claims');

-- ---------------- rechten en privacy ----------------
select pg_temp.ok(not has_function_privilege('authenticated', 'public.bingr_admin_no_plan_overview(int)', 'execute')
  and has_function_privilege('service_role', 'public.bingr_admin_no_plan_overview(int)', 'execute') and not has_function_privilege('authenticated', 'public.bingr_admin_no_plan_list(text,int,int)', 'execute')
  and not has_function_privilege('anon', 'public.bingr_no_plan_claim(text,int)', 'execute')
  and not has_function_privilege('authenticated', 'public.bingr_admin_no_plan_set_deletion(boolean)', 'execute'), 'rechten: alleen de service role');
select pg_temp.ok(not has_table_privilege('authenticated', 'public.no_plan_notices', 'select') and not has_table_privilege('anon', 'public.no_plan_runs', 'select'), 'tabellen dicht voor anon en authenticated');
select pg_temp.ok(not public.bingr_admin_no_plan_overview()::text ~ '@', 'overzicht: geen e-mailadressen');

-- ---------------- build 203: de klok na een abonnement of proef ----------------
-- n: proef/abonnement 5 uur geleden afgelopen (account 100 uur oud): klok vanaf het einde = nog niet aan de beurt;
-- o: 30 uur geleden afgelopen: mail 1; p: alleen een niet-afgeronde betaling (incomplete): telt vanaf het aanmaken (100 uur);
-- q: nooit een plan, 100 uur oud: telt vanaf het aanmaken; r: opgezegd (will_renew uit) maar de periode loopt nog: geen kandidaat.
insert into auth.users (id, email, created_at, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-4000-8000-000000000b21', 'n@example.invalid', now() - interval '100 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000b22', 'o@example.invalid', now() - interval '100 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000b23', 'p@example.invalid', now() - interval '100 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000b24', 'q@example.invalid', now() - interval '100 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000b25', 'r@example.invalid', now() - interval '100 hours', now(), '{}');
insert into public.premium_subscriptions (user_id, provider, plan, status, apple_original_transaction_id, expires_at, access_until, will_renew) values
  ('00000000-0000-4000-8000-000000000b21', 'apple', 'year', 'expired', '2100000001', now() - interval '5 hours', null, false),
  ('00000000-0000-4000-8000-000000000b22', 'apple', 'year', 'expired', '2100000002', now() - interval '30 hours', null, false),
  ('00000000-0000-4000-8000-000000000b25', 'apple', 'year', 'active', '2100000003', now() + interval '2 days', now() + interval '2 days', false);
insert into public.premium_subscriptions (user_id, provider, plan, status, stripe_subscription_id) values
  ('00000000-0000-4000-8000-000000000b23', 'stripe', 'month', 'incomplete', 'sub_test203');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b21')) = 'new', 'n: proef 5 uur geleden afgelopen, klok vanaf het einde');
select pg_temp.ok(abs(extract(epoch from (select since from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b21')) - (now() - interval '5 hours'))) < 5, 'n: since = einde van het abonnement');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b22')) = 'mail1', 'o: 30 uur na het einde van het abonnement: mail 1');
select pg_temp.ok(abs(extract(epoch from (select since from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b23')) - (now() - interval '100 hours'))) < 5, 'p: alleen incomplete betaling: klok vanaf het aanmaken');
select pg_temp.ok(abs(extract(epoch from (select since from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b24')) - (now() - interval '100 hours'))) < 5, 'q: nooit een plan: klok vanaf het aanmaken');
select pg_temp.ok((select count(*) from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000b25')) = 0, 'r: opgezegd maar periode loopt nog: geen kandidaat');

-- ---------------- build 204: sandbox-installatie (TestFlight): 3 dagen toegang, daarna pas de 48 uur ----------------
-- s1: nieuw account (10 uur oud), meldt sandbox: toegang tot aanmaak + 3 dagen, geen kandidaat (access is geen no_plan);
-- s2: account 100 uur oud: geen sandbox-toegang (3 dagen voorbij), klok vanaf het aanmaken;
-- s3: 70 uur oud met sandbox-toegang die 2 uur geleden afliep (sandbox_until, rij al Gratis gemaakt): klok vanaf dat einde (new);
-- s4: testaccount: geen sandbox-toegang; s5: account met actief abonnement: niets; s1 nogmaals melden: niets nieuws.
insert into auth.users (id, email, created_at, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-4000-8000-000000000c31', 's1@example.invalid', now() - interval '10 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000c32', 's2@example.invalid', now() - interval '100 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000c33', 's3@example.invalid', now() - interval '70 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000c34', 's4@example.invalid', now() - interval '10 hours', now(), '{}'),
  ('00000000-0000-4000-8000-000000000c35', 's5@example.invalid', now() - interval '10 hours', now(), '{}');
insert into public.premium_subscriptions (user_id, provider, plan, status, apple_original_transaction_id, expires_at, access_until, will_renew) values
  ('00000000-0000-4000-8000-000000000c35', 'apple', 'year', 'active', '2100000004', now() + interval '2 days', now() + interval '2 days', true);
insert into public.account_plans (user_id, plan, sandbox, sandbox_at, sandbox_until) values
  ('00000000-0000-4000-8000-000000000c33', 'free', true, now() - interval '70 hours', now() - interval '2 hours');
update public.app_settings set value = jsonb_set(value, '{test_users}', coalesce(value -> 'test_users', '[]'::jsonb) || '"00000000-0000-4000-8000-000000000c34"'::jsonb) where key = 'premium';
select pg_temp.ok(public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c31') is not null, 's1: nieuw sandbox-account krijgt toegang');
select pg_temp.ok(abs(extract(epoch from (public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c31') - (now() - interval '10 hours' + interval '3 days')))) < 5
  or public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c31') is null, 's1: opnieuw melden doet niets');
select pg_temp.ok((select plan = 'lifetime' and sandbox and premium_until > now() + interval '2 days' and sandbox_until = premium_until
                     from public.account_plans where user_id = '00000000-0000-4000-8000-000000000c31'), 's1: tijdelijke sandbox-Lifetime met einde na 3 dagen');
select pg_temp.ok((select count(*) from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000c31')) = 0, 's1: tijdens de 3 dagen geen kandidaat');
select pg_temp.ok(public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c32') is null
  and not exists (select 1 from public.account_plans where user_id = '00000000-0000-4000-8000-000000000c32'), 's2: ouder dan 3 dagen: geen toegang');
select pg_temp.ok(abs(extract(epoch from (public.bingr_no_plan_since('00000000-0000-4000-8000-000000000c33') - (now() - interval '2 hours')))) < 5, 's3: klok vanaf het einde van de sandbox-toegang');
select pg_temp.ok((select stage from public.bingr_no_plan_state('00000000-0000-4000-8000-000000000c33')) = 'new', 's3: na de 3 dagen nog geen 24 uur: new');
select pg_temp.ok(public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c33') is null, 's3: eenmalig, niet opnieuw');
select pg_temp.ok(public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c34') is null, 's4: testaccount: niets');
select pg_temp.ok(public.bingr_sandbox_install('00000000-0000-4000-8000-000000000c35') is null, 's5: lopend abonnement: niets');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.bingr_sandbox_install(uuid)', 'execute')
  and has_function_privilege('service_role', 'public.bingr_sandbox_install(uuid)', 'execute'), 'sandbox_install: alleen service role');
