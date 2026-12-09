-- Unittests van build 226 (BingrTV). Draait via bingrtv_test.sh in een tijdelijke database. Alleen testgegevens.
create function pg_temp.ok(c boolean, msg text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'MISLUKT: %', msg; end if;
end $$;
create function pg_temp.fails(q text, msg text) returns void language plpgsql as $$
begin
  begin execute q; exception when sqlstate '22023' then return; end;
  raise exception 'MISLUKT (geen fout): %', msg;
end $$;

create function pg_temp.fails_any(q text, msg text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then return; end;
  raise exception 'MISLUKT (geen fout): %', msg;
end $$;

insert into public.bingrtv_items (id, title, video_path, cover_path) values
  ('00000000-0000-4000-8000-0000000000a1', 'Test een', 'a/een.mp4', 'a/een.jpg'),
  ('00000000-0000-4000-8000-0000000000a2', 'Test twee', 'a/twee.mp4', 'a/twee.jpg');
select pg_temp.ok((select visible and sort = 100 and video_hd_path is null from public.bingrtv_items where title = 'Test een'), 'standaardwaarden');

-- poster optioneel (kolom bestaat, standaard null) en idempotent toe te voegen
select pg_temp.ok((select poster_path is null from public.bingrtv_items where title = 'Test een'), 'poster standaard null');
update public.bingrtv_items set poster_path = 'a/een_poster.jpg' where title = 'Test een';
select pg_temp.ok((select poster_path = 'a/een_poster.jpg' from public.bingrtv_items where title = 'Test een'), 'poster bewaard');

-- eerste melding: seconds 0
select pg_temp.ok(public.bingr_bingrtv_event('11111111-1111-4111-8111-111111111111', '00000000-0000-4000-8000-0000000000a1', 'live', 'ios', 'iPhone 15', 0), 'start');
select pg_temp.ok((select seconds = 0 from public.bingrtv_events), 'seconds 0');
-- verder: maximum, nooit lager
select public.bingr_bingrtv_event('11111111-1111-4111-8111-111111111111', '00000000-0000-4000-8000-0000000000a1', 'live', 'ios', 'iPhone 15', 120);
select public.bingr_bingrtv_event('11111111-1111-4111-8111-111111111111', '00000000-0000-4000-8000-0000000000a1', 'live', 'ios', 'iPhone 15', 60);
select pg_temp.ok((select seconds = 120 and count(*) over () = 1 from public.bingrtv_events), 'maximum, één rij per sessie');
-- item, scherm en apparaat van de eerste melding blijven staan
select public.bingr_bingrtv_event('11111111-1111-4111-8111-111111111111', '00000000-0000-4000-8000-0000000000a2', 'series', 'android', 'Pixel', 300);
select pg_temp.ok((select item_id = '00000000-0000-4000-8000-0000000000a1' and surface = 'live' and platform = 'ios' and device = 'iPhone 15' and seconds = 300 from public.bingrtv_events), 'eerste item blijft');
-- grenzen: negatief wordt 0, enorm wordt 86400, device en platform afgekapt
select public.bingr_bingrtv_event('22222222-2222-4222-8222-222222222222', '00000000-0000-4000-8000-0000000000a2', 'series', 'tvos', repeat('x', 100), -5);
select pg_temp.ok((select seconds = 0 and length(device) = 40 from public.bingrtv_events where session like '2222%'), 'negatief en lange naam');
select public.bingr_bingrtv_event('22222222-2222-4222-8222-222222222222', '00000000-0000-4000-8000-0000000000a2', 'series', 'tvos', 'x', 999999999);
select pg_temp.ok((select seconds = 86400 from public.bingrtv_events where session like '2222%'), 'maximaal 24 uur');
-- onbekend item: false, geen rij
select pg_temp.ok(public.bingr_bingrtv_event('33333333-3333-4333-8333-333333333333', '00000000-0000-4000-8000-0000000000ff', 'live', 'web', null, 1) = false, 'onbekend item');
select pg_temp.ok((select count(*) = 2 from public.bingrtv_events), 'geen rij voor onbekend item');
-- validatie
select pg_temp.fails($q$select public.bingr_bingrtv_event('44444444-4444-4444-8444-444444444444', '00000000-0000-4000-8000-0000000000a1', 'film', 'web', null, 1)$q$, 'scherm film');
select pg_temp.fails($q$select public.bingr_bingrtv_event('kort', '00000000-0000-4000-8000-0000000000a1', 'live', 'web', null, 1)$q$, 'korte sessie');
-- totalen per item
select pg_temp.ok((select plays = 1 and seconds = 300 from public.bingr_admin_bingrtv_totals() where item_id = '00000000-0000-4000-8000-0000000000a1'), 'totalen item 1');
select pg_temp.ok((select plays = 1 and seconds = 86400 from public.bingr_admin_bingrtv_totals() where item_id = '00000000-0000-4000-8000-0000000000a2'), 'totalen item 2');
-- verwijderen van een item ruimt de sessies op (cascade)
delete from public.bingrtv_items where id = '00000000-0000-4000-8000-0000000000a2';
select pg_temp.ok((select count(*) = 1 from public.bingrtv_events), 'cascade');
-- rechten: alleen service role; RLS aan
select pg_temp.ok(not has_function_privilege('anon', 'public.bingr_bingrtv_event(text, uuid, text, text, text, int)', 'execute'), 'anon mag geen event');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.bingr_admin_bingrtv_totals()', 'execute'), 'authenticated mag geen totalen');
select pg_temp.ok(has_function_privilege('service_role', 'public.bingr_bingrtv_event(text, uuid, text, text, text, int)', 'execute'), 'service_role mag event');
select pg_temp.ok(not has_table_privilege('anon', 'public.bingrtv_items', 'select') and not has_table_privilege('authenticated', 'public.bingrtv_events', 'select'), 'geen tabelrechten');
select pg_temp.ok((select bool_and(relrowsecurity) from pg_class where relname in ('bingrtv_items', 'bingrtv_events', 'bingrtv_series')), 'RLS aan');

-- ===== build 228: series, afleveringen en plaatsing =====
select pg_temp.ok((select show_live and show_series and series_id is null and season = 1 and episode = 1 from public.bingrtv_items where title = 'Test een'), 'bestaande rij: beide plekken, geen serie, S1 E1');
insert into public.bingrtv_series (id, title, cover_path) values ('00000000-0000-4000-8000-0000000000b1', 'Serie een', 's/een.jpg');
select pg_temp.ok((select visible and sort = 100 and poster_path is null and description is null from public.bingrtv_series), 'serie standaardwaarden');
update public.bingrtv_items set series_id = '00000000-0000-4000-8000-0000000000b1', season = 2, episode = 5, show_live = false where title = 'Test een';
select pg_temp.ok((select series_id is not null and season = 2 and episode = 5 and not show_live and show_series from public.bingrtv_items where title = 'Test een'), 'video in serie gezet');
-- minstens één plek
select pg_temp.fails_any($q$update public.bingrtv_items set show_live = false, show_series = false where title = 'Test een'$q$, 'geen plek');
select pg_temp.fails_any($q$update public.bingrtv_items set series_id = '00000000-0000-4000-8000-0000000000ee' where title = 'Test een'$q$, 'onbekende serie');
-- serie verwijderen: video blijft los over
delete from public.bingrtv_series where id = '00000000-0000-4000-8000-0000000000b1';
select pg_temp.ok((select series_id is null from public.bingrtv_items where title = 'Test een'), 'video blijft bestaan, series_id null');
select pg_temp.ok((select count(*) = 1 from public.bingrtv_items), 'video niet verwijderd');
select pg_temp.ok((select relrowsecurity from pg_class where relname = 'bingrtv_series') and not has_table_privilege('anon', 'public.bingrtv_series', 'select') and not has_table_privilege('authenticated', 'public.bingrtv_series', 'insert'), 'serie: RLS aan, geen tabelrechten');
