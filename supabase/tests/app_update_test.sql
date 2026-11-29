-- Unittests van build 201 (verplichte update). Draait via app_update_test.sh in een tijdelijke database.
create function pg_temp.ok(c boolean, msg text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'MISLUKT: %', msg; end if;
end $$;
create function pg_temp.fails(q text, msg text) returns void language plpgsql as $$
begin
  begin execute q; exception when sqlstate '22023' then return; end;
  raise exception 'MISLUKT (geen fout): %', msg;
end $$;

-- standaard UIT
select pg_temp.ok(public.bingr_admin_app_update_get() =
  '{"apple": {"enabled": false, "min_build": 0, "url": null}, "android": {"enabled": false, "min_build": 0, "url": null}}'::jsonb, 'standaard uit');
-- tweede blok-run heeft niets overschreven
select public.bingr_admin_app_update_set('android', true, 205, 'https://example.invalid/apk');
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{android,enabled}') = 'true', 'android aan');
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{android,min_build}') = '205', 'android min_build');
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{android,url}') = 'https://example.invalid/apk', 'android url');
-- apple blijft onaangeroerd
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{apple,enabled}') = 'false', 'apple blijft uit');
-- lege url -> null; spaties weg
select public.bingr_admin_app_update_set('android', true, 205, '   ');
select pg_temp.ok((public.bingr_admin_app_update_get() #> '{android,url}') = 'null'::jsonb, 'lege url = null');
select public.bingr_admin_app_update_set('apple', false, 0, null);
-- validatie
select pg_temp.fails($q$select public.bingr_admin_app_update_set('web', true, 1, null)$q$, 'groep web');
select pg_temp.fails($q$select public.bingr_admin_app_update_set(null, true, 1, null)$q$, 'groep null');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', null, 1, null)$q$, 'enabled null');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', true, -1, null)$q$, 'min_build -1');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', true, 100001, null)$q$, 'min_build te groot');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', true, null, null)$q$, 'min_build null');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', true, 1, 'http://example.invalid/x')$q$, 'http');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', true, 1, 'javascript:alert(1)')$q$, 'javascript');
select pg_temp.fails($q$select public.bingr_admin_app_update_set('apple', true, 1, 'https://a b')$q$, 'spatie in url');
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{apple,enabled}') = 'false', 'mislukte set verandert niets');
select public.bingr_admin_app_update_set('apple', true, 100000, 'https://apps.apple.com/nl/app/bingr/id1');
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{apple,min_build}') = '100000', 'grens 100000');
-- ontbrekende sleutel: de lezer valt terug op de standaard
delete from public.app_settings where key = 'app_update';
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{android,enabled}') = 'false', 'zonder rij: uit');
select public.bingr_admin_app_update_set('apple', true, 3, null);
select pg_temp.ok((public.bingr_admin_app_update_get() #>> '{apple,min_build}') = '3', 'set maakt de rij aan');
-- rechten: alleen service role
select pg_temp.ok(has_function_privilege('service_role', 'public.bingr_admin_app_update_get()', 'execute'), 'service_role get');
select pg_temp.ok(has_function_privilege('service_role', 'public.bingr_admin_app_update_set(text, boolean, int, text)', 'execute'), 'service_role set');
select pg_temp.ok(not has_function_privilege('anon', 'public.bingr_admin_app_update_get()', 'execute'), 'anon get');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.bingr_admin_app_update_set(text, boolean, int, text)', 'execute'), 'authenticated set');
