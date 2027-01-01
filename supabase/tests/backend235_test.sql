-- Unittests build 235 op het volledige schema (schema_full_test.sh): stream_start met "waarschijnlijk stuk", stream_stop,
-- de ene bingr_cleanup met zijn planning, revisies van account_state (compare-and-swap) en eenmalige actietokens.
-- Elke controle stopt met een fout als hij niet klopt. Alleen nepgegevens.
create or replace function pg_temp.check(ok boolean, msg text) returns void language plpgsql as $$
begin if not coalesce(ok, false) then raise exception 'mislukt: %', msg; end if; end $$;

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-000000000001', 'a@example.invalid'),
  ('00000000-0000-4000-8000-000000000002', 'b@example.invalid');

create or replace function pg_temp.start(u uuid, dev text, lim int, stale int default null) returns jsonb language sql as $$
  select public.bingr_stream_start(u, dev, 'p1', 'Profiel', 'Titel', 'movie', 'c-' || dev, lim, 90,
    null, null, 'Europe/Amsterdam', false, null, null, null, null, stale)
$$;
create or replace function pg_temp.age(u uuid, dev text, secs int) returns void language sql as $$
  update public.account_streams set last_ping = now() - make_interval(secs => secs) where user_id = u and device_id = dev
$$;

-- ---- streams: limiet 1 ----
select pg_temp.check((pg_temp.start('00000000-0000-4000-8000-000000000001', 'A', 1, 45)->>'ok')::boolean, 'A start');
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 1, 45)->>'error' = 'stream_limit', 'A is vers: B geweigerd');
-- 40 s geleden is nog vers (drempel 45)
select pg_temp.age('00000000-0000-4000-8000-000000000001', 'A', 40);
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 1, 45)->>'error' = 'stream_limit', 'A 40 s: nog vers');
-- 60 s geleden, zonder stale-parameter (oude aanroeper): zoals voorheen geweigerd
select pg_temp.age('00000000-0000-4000-8000-000000000001', 'A', 60);
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 1)->>'error' = 'stream_limit', 'zonder stale: zoals voorheen');
-- een te lage of te hoge drempel wordt genegeerd (< 30 of >= ttl)
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 1, 10)->>'error' = 'stream_limit', 'drempel 10 genegeerd');
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 1, 90)->>'error' = 'stream_limit', 'drempel = ttl genegeerd');
-- met stale 45: A (60 s) is waarschijnlijk stuk, B mag
select pg_temp.check((pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 1, 45)->>'ok')::boolean, 'stale A weg, B start');
select pg_temp.check(not exists (select 1 from public.account_streams where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'A'), 'A is weg');
select pg_temp.check((select by_device = 'B' from public.account_stream_stops where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'A'), 'markering voor A (gestopt door B)');
select pg_temp.check((select ended_at is not null from public.account_watch_log where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'A'), 'geschiedenis van A afgesloten');
-- A probeert opnieuw: B is vers, dus geweigerd (de limiet is niet te omzeilen)
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'A', 1, 45)->>'error' = 'stream_limit', 'A terug: B vers, geweigerd');

-- ---- streams: limiet 2, alleen zoveel weghalen als nodig ----
delete from public.account_streams where user_id = '00000000-0000-4000-8000-000000000001';
select pg_temp.start('00000000-0000-4000-8000-000000000001', 'A', 2, 45);
select pg_temp.start('00000000-0000-4000-8000-000000000001', 'B', 2, 45);
select pg_temp.age('00000000-0000-4000-8000-000000000001', 'A', 60);
select pg_temp.check((pg_temp.start('00000000-0000-4000-8000-000000000001', 'C', 2, 45)->>'ok')::boolean, 'C start (A stuk)');
select pg_temp.check((select array_agg(device_id order by device_id) = array['B', 'C'] from public.account_streams where user_id = '00000000-0000-4000-8000-000000000001'), 'B en C lopen, A weg');
select pg_temp.check(pg_temp.start('00000000-0000-4000-8000-000000000001', 'D', 2, 45)->>'error' = 'stream_limit', 'B en C vers: D geweigerd');
-- twee stuk bij limiet 2: alleen de oudste weg
select pg_temp.age('00000000-0000-4000-8000-000000000001', 'B', 80);
select pg_temp.age('00000000-0000-4000-8000-000000000001', 'C', 70);
select pg_temp.check((pg_temp.start('00000000-0000-4000-8000-000000000001', 'D', 2, 45)->>'ok')::boolean, 'D start');
select pg_temp.check((select array_agg(device_id order by device_id) = array['C', 'D'] from public.account_streams where user_id = '00000000-0000-4000-8000-000000000001'), 'oudste (B) weg, C blijft tot nodig');
-- een ander account is onafhankelijk
select pg_temp.check((pg_temp.start('00000000-0000-4000-8000-000000000002', 'A', 1, 45)->>'ok')::boolean, 'ander account');

-- ---- stream_stop: idempotent ----
select pg_temp.check((public.bingr_stream_stop('00000000-0000-4000-8000-000000000001', 'nietbestaand')->>'ok')::boolean
  and not (public.bingr_stream_stop('00000000-0000-4000-8000-000000000001', 'nietbestaand')->>'was_active')::boolean, 'stop zonder stream is ok');
select pg_temp.check((public.bingr_stream_stop('00000000-0000-4000-8000-000000000001', 'D')->>'was_active')::boolean, 'stop D: was actief');
select pg_temp.check(not exists (select 1 from public.account_streams where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'D'), 'D weg');
select pg_temp.check(not (public.bingr_stream_stop('00000000-0000-4000-8000-000000000001', 'D')->>'was_active')::boolean, 'tweede stop: no-op');
select pg_temp.check((select ended_at is not null from public.account_watch_log where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'D'), 'geschiedenis D afgesloten');
-- stoppen vanaf een ander apparaat: markering
select public.bingr_stream_stop('00000000-0000-4000-8000-000000000001', 'C', 90, 'D');
select pg_temp.check((select by_device = 'D' from public.account_stream_stops where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'C'), 'markering bij stoppen op ander apparaat');
select pg_temp.check(not exists (select 1 from public.account_stream_stops where user_id = '00000000-0000-4000-8000-000000000001' and device_id = 'D'), 'eigen stop geeft geen markering');
-- ruimt na start weer vrij: na stop kan een nieuwe stream meteen
select pg_temp.check((pg_temp.start('00000000-0000-4000-8000-000000000001', 'E', 1, 45)->>'ok')::boolean, 'na stop direct vrij');

-- ---- rechten ----
select pg_temp.check(not has_function_privilege('anon', 'public.bingr_stream_stop(uuid, text, int, text)', 'execute'), 'anon mag stream_stop niet');
select pg_temp.check(has_function_privilege('service_role', 'public.bingr_stream_stop(uuid, text, int, text)', 'execute'), 'service_role mag stream_stop');
select pg_temp.check((select count(*) = 1 from pg_proc where proname = 'bingr_stream_start'), 'één bingr_stream_start (geen overload)');
select pg_temp.check((select count(*) = 1 from pg_proc where proname = 'bingr_cleanup'), 'één bingr_cleanup');

-- ---- bingr_cleanup en zijn planning ----
select pg_temp.check((select schedule = '*/10 * * * *' and command ilike '%bingr_cleanup%' from cron.job where jobname = 'bingr-cleanup'), 'bingr-cleanup staat in pg_cron');
select pg_temp.check((select count(*) = 1 from cron.job where jobname = 'bingr-cleanup'), 'twee keer laden = één taak');
insert into public.account_streams (user_id, device_id, last_ping) values ('00000000-0000-4000-8000-000000000002', 'oud', now() - interval '2 days');
insert into public.device_codes (code, poll_secret, expires_at) values ('ZZZZZZ', 's', now() - interval '1 minute');
insert into public.rate_limits (key, bucket, hits) values ('t', now() - interval '1 hour', 1);
insert into public.account_action_tokens (token_hash, user_id, kind, expires_at) values (repeat('a', 64), '00000000-0000-4000-8000-000000000002', 'delete_account', now() - interval '3 days');
select public.bingr_cleanup();
select pg_temp.check(not exists (select 1 from public.account_streams where device_id = 'oud'), 'cleanup: oude stream weg');
select pg_temp.check(not exists (select 1 from public.device_codes where code = 'ZZZZZZ'), 'cleanup: verlopen tv-code weg');
select pg_temp.check(not exists (select 1 from public.rate_limits where key = 't'), 'cleanup: oude limiettelling weg');
select pg_temp.check(not exists (select 1 from public.account_action_tokens where token_hash = repeat('a', 64)), 'cleanup: oud token weg');
select pg_temp.check((select count(*) = 1 from public.account_streams where user_id = '00000000-0000-4000-8000-000000000002' and device_id = 'A'), 'cleanup: verse stream blijft');

-- ---- account_state: revisies ----
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'profile.x', 'enc1:a', null, now())->>'rev')::bigint = 1, 'eerste schrijf = rev 1');
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'profile.x', 'enc1:b', null, now())->>'rev')::bigint = 2, 'zonder base_rev: rev 2');
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'profile.x', 'enc1:c', 2, now())->>'rev')::bigint = 3, 'base_rev 2 klopt: rev 3');
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'profile.x', 'enc1:d', 2, now())->>'conflict')::boolean, 'base_rev 2 is verouderd: conflict');
select pg_temp.check((select data = 'enc1:c' and rev = 3 from public.account_state where user_id = '00000000-0000-4000-8000-000000000001' and section = 'profile.x'), 'conflict schrijft niets');
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'profile.x', 'enc1:d', 2, now())->>'rev')::bigint = 3
  and (public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'profile.x', 'enc1:d', 2, now())->>'data') = 'enc1:c', 'conflict geeft rev en data van de server');
-- aanmaken alleen als hij niet bestaat (base_rev 0)
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'new.sec', 'enc1:n', 0, now())->>'rev')::bigint = 1, 'base_rev 0: aanmaken');
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'new.sec', 'enc1:n2', 0, now())->>'conflict')::boolean, 'base_rev 0 op bestaande sectie: conflict');
select pg_temp.check((public.bingr_state_put('00000000-0000-4000-8000-000000000001', 'gone.sec', 'enc1:n', 5, now())->>'rev')::bigint = 0, 'base_rev op ontbrekende sectie: conflict rev 0');
-- een rechtstreekse update (oudere code) telt ook mee
update public.account_state set data = 'enc1:z' where user_id = '00000000-0000-4000-8000-000000000001' and section = 'profile.x';
select pg_temp.check((select rev = 4 from public.account_state where user_id = '00000000-0000-4000-8000-000000000001' and section = 'profile.x'), 'directe update verhoogt rev');
-- secties zijn onafhankelijk
select pg_temp.check((select rev = 1 from public.account_state where user_id = '00000000-0000-4000-8000-000000000001' and section = 'new.sec'), 'andere sectie ongemoeid');
select pg_temp.check(not has_function_privilege('authenticated', 'public.bingr_state_put(uuid, text, text, bigint, timestamptz)', 'execute'), 'authenticated mag state_put niet');

-- ---- actietokens ----
select pg_temp.check(public.bingr_action_token_create('00000000-0000-4000-8000-000000000001', 'delete_account', repeat('b', 64), 900) > now(), 'token klaargezet');
select pg_temp.check(public.bingr_action_token_use(repeat('b', 64), 'export') is null, 'andere soort werkt niet');
select pg_temp.check(public.bingr_action_token_use(repeat('c', 64), 'delete_account') is null, 'onbekend token werkt niet');
select pg_temp.check(public.bingr_action_token_use(repeat('b', 64), 'delete_account') = '00000000-0000-4000-8000-000000000001', 'token werkt één keer');
select pg_temp.check(public.bingr_action_token_use(repeat('b', 64), 'delete_account') is null, 'tweede keer werkt niet');
-- een nieuw token laat het vorige vervallen
select public.bingr_action_token_create('00000000-0000-4000-8000-000000000001', 'delete_account', repeat('d', 64), 900);
select public.bingr_action_token_create('00000000-0000-4000-8000-000000000001', 'delete_account', repeat('e', 64), 900);
select pg_temp.check(public.bingr_action_token_use(repeat('d', 64), 'delete_account') is null, 'vorig token vervallen');
select pg_temp.check(public.bingr_action_token_use(repeat('e', 64), 'delete_account') is not null, 'laatste token werkt');
-- verlopen
select public.bingr_action_token_create('00000000-0000-4000-8000-000000000001', 'delete_account', repeat('f', 64), 900);
update public.account_action_tokens set expires_at = now() - interval '1 second' where token_hash = repeat('f', 64);
select pg_temp.check(public.bingr_action_token_use(repeat('f', 64), 'delete_account') is null, 'verlopen token werkt niet');
-- slechte hash
do $$ begin
  perform public.bingr_action_token_create('00000000-0000-4000-8000-000000000001', 'delete_account', 'kort', 900);
  raise exception 'mislukt: korte hash moet falen';
exception when sqlstate '22023' then null; end $$;
-- account weg = tokens weg (cascade)
select public.bingr_action_token_create('00000000-0000-4000-8000-000000000002', 'delete_account', repeat('9', 64), 900);
delete from auth.users where id = '00000000-0000-4000-8000-000000000002';
select pg_temp.check(not exists (select 1 from public.account_action_tokens where token_hash = repeat('9', 64)), 'cascade bij verwijderen account');
select pg_temp.check(not has_table_privilege('anon', 'public.account_action_tokens', 'select'), 'anon leest geen tokens');
select pg_temp.check(not public.bingr_has_password('00000000-0000-4000-8000-000000000001'), 'zonder wachtwoord');
update auth.users set encrypted_password = 'x' where id = '00000000-0000-4000-8000-000000000001';
select pg_temp.check(public.bingr_has_password('00000000-0000-4000-8000-000000000001'), 'met wachtwoord');
