-- Bingr-accounts: tabel voor tv-koppelcodes (QR-login op Apple TV, Android TV en Fire TV).
-- Alleen de Edge Function (service role) leest en schrijft hierin; RLS zonder policies houdt alle anderen buiten.
create table if not exists public.device_codes (
  code        text primary key,
  poll_secret text not null,
  device      text,
  user_id     uuid references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null
);
alter table public.device_codes enable row level security;
revoke all on public.device_codes from anon, authenticated;
create index if not exists device_codes_expires_idx on public.device_codes (expires_at);

-- Profielen per account (migratie van bestaande profielen + delen tussen iOS, tvOS, macOS en Android).
-- Eén rij per account; `profiles` is een JSON-lijst (zie docs/ACCOUNT.md). Pincodes en eigen foto's gaan hier niet in.
create table if not exists public.account_data (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  profiles   jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.account_data enable row level security;
drop policy if exists "eigen gegevens lezen" on public.account_data;
drop policy if exists "eigen gegevens schrijven" on public.account_data;
drop policy if exists "eigen gegevens wijzigen" on public.account_data;
create policy "eigen gegevens lezen"    on public.account_data for select to authenticated using (user_id = auth.uid());
create policy "eigen gegevens schrijven" on public.account_data for insert to authenticated with check (user_id = auth.uid());
create policy "eigen gegevens wijzigen" on public.account_data for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update on public.account_data to authenticated;

-- Gekoppelde apparaten per account (max. 10). Alleen de Edge Function (service role) schrijft hierin.
create table if not exists public.account_devices (
  user_id      uuid not null references auth.users(id) on delete cascade,
  device_id    text not null,
  name         text not null default '',
  platform     text not null default '',
  session_id   uuid,
  created_at   timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  primary key (user_id, device_id)
);
alter table public.account_devices enable row level security;
revoke all on public.account_devices from anon, authenticated;

-- Sessie van een verwijderd apparaat intrekken (refresh tokens vervallen mee), zodat het apparaat uitlogt.
create or replace function public.revoke_session(sid uuid) returns void
language sql security definer set search_path = auth, public as $$
  delete from auth.sessions where id = sid;
$$;
revoke all on function public.revoke_session(uuid) from public, anon, authenticated;
grant execute on function public.revoke_session(uuid) to service_role;

-- Profielfoto's per account: privé-bucket "avatars", pad <user_id>/<profiel_id>.jpg; alleen de eigenaar kan erbij.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', false, 1048576, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = 1048576, allowed_mime_types = array['image/jpeg'];
drop policy if exists "avatars eigen lezen" on storage.objects;
drop policy if exists "avatars eigen toevoegen" on storage.objects;
drop policy if exists "avatars eigen wijzigen" on storage.objects;
drop policy if exists "avatars eigen verwijderen" on storage.objects;
create policy "avatars eigen lezen" on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
-- build 146: alleen <eigen user_id>/<profiel-id>.jpg (één map diep, geen andere namen), en wijzigen ook met with check:
-- zonder with check kon een bestand via "verplaatsen" (update van name) in de map van een ander account belanden.
create policy "avatars eigen toevoegen" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text
    and name ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}\.jpg$');
create policy "avatars eigen wijzigen" on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text
    and name ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}\.jpg$');
create policy "avatars eigen verwijderen" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

-- Afbeeldingen van eigen mailings uit het beheer (bingr-beheer, functie admin, actie mailing_image_upload): openbare bucket
-- "mail-assets" (de afbeelding moet in elke mailclient zonder inlog te laden zijn), alleen PNG, JPEG en GIF tot 2 MB.
-- Bewust geen policies op storage.objects voor deze bucket: anon en authenticated kunnen er niets uploaden, wijzigen,
-- verwijderen of opsommen; lezen gaat alleen via de openbare URL van één bestand. Schrijven alleen met de service role
-- (de functie admin), met een willekeurige naam m/<jjjj>/<mm>/<32 hex>.<ext> zonder persoonsgegevens. Geen changelog (beheer).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mail-assets', 'mail-assets', true, 2097152, array['image/png', 'image/jpeg', 'image/gif'])
on conflict (id) do update set public = true, file_size_limit = 2097152, allowed_mime_types = array['image/png', 'image/jpeg', 'image/gif'];

-- Land-IP-tabel voor device-auth (_shared/geoip.ts): privé-bucket "geoip" met alleen country.bin.gz (DB-IP "IP to Country
-- Lite", CC BY 4.0, compact gemaakt door tools/geoip_build.py; workflow GeoIP werkt hem maandelijks bij). Geen policies: alleen de
-- service role leest en schrijft. Bevat geen gegevens van gebruikers.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('geoip', 'geoip', false, 10485760, array['application/gzip', 'application/octet-stream'])
on conflict (id) do update set public = false, file_size_limit = 10485760, allowed_mime_types = array['application/gzip', 'application/octet-stream'];

-- Servers en afspeellijsten per account, versleuteld (AES-GCM) door de Edge Function met BINGR_SOURCES_KEY.
-- Alleen de Edge Function (service role) leest en schrijft hierin.
create table if not exists public.account_sources (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  data       text not null,
  updated_at timestamptz not null default now()
);
alter table public.account_sources enable row level security;
revoke all on public.account_sources from anon, authenticated;

-- Overige accountgegevens per onderdeel (koppelingen, instellingen, gegevens per profiel, herinneringen), versleuteld door de Edge Function.
create table if not exists public.account_state (
  user_id    uuid not null references auth.users(id) on delete cascade,
  section    text not null,
  data       text not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, section)
);
alter table public.account_state enable row level security;
revoke all on public.account_state from anon, authenticated;

-- >>> unittest trakt-stats
-- Diagnose van de Trakt-keten: tellers per dag, platform en soort (conn_kept_token = een verouderd token is niet teruggezet,
-- refresh_invalid_grant = een app meldt dat Trakt het refreshtoken weigerde, config_trakt_denied = geen Trakt-sleutels omdat het
-- account geen Lifetime is, …; de lijst staat in _shared/trakt_state.ts). Geen account, geen token, geen titel. 90 dagen bewaard.
create table if not exists public.trakt_sync_stats (
  day      date not null default (now() at time zone 'utc')::date,
  platform text not null check (char_length(platform) <= 20),
  kind     text not null check (char_length(kind) <= 40),
  n        bigint not null default 0,
  primary key (day, platform, kind)
);
alter table public.trakt_sync_stats enable row level security;
revoke all on public.trakt_sync_stats from anon, authenticated;
create or replace function public.bingr_trakt_count(p_platform text, p_kind text, p_n int default 1) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_kind is null or p_kind !~ '^[a-z_]{1,40}$' then return; end if;
  insert into public.trakt_sync_stats (day, platform, kind, n)
  values ((now() at time zone 'utc')::date, left(coalesce(nullif(p_platform, ''), 'unknown'), 20), p_kind, greatest(least(coalesce(p_n, 1), 50), 1))
  on conflict (day, platform, kind) do update set n = public.trakt_sync_stats.n + excluded.n;
  if random() < 0.01 then delete from public.trakt_sync_stats where day < (now() at time zone 'utc')::date - 90; end if;
end $$;
revoke all on function public.bingr_trakt_count(text, text, int) from public, anon, authenticated;
grant execute on function public.bingr_trakt_count(text, text, int) to service_role;
-- Overzicht voor het beheer: per soort en platform het aantal in de laatste p_days dagen (1 t/m 90).
create or replace function public.bingr_trakt_stats(p_days int default 14) returns table (kind text, platform text, n bigint, last_day date)
language sql security definer set search_path = public as $$
  select s.kind, s.platform, sum(s.n)::bigint, max(s.day) from public.trakt_sync_stats s
   where s.day >= (now() at time zone 'utc')::date - (greatest(least(coalesce(p_days, 14), 90), 1) - 1)
   group by s.kind, s.platform order by s.kind, s.platform
$$;
revoke all on function public.bingr_trakt_stats(int) from public, anon, authenticated;
grant execute on function public.bingr_trakt_stats(int) to service_role;
-- <<< unittest trakt-stats

-- Eigen apparaatnaam (build 45): een zelfgekozen naam wordt niet meer overschreven bij het registreren.
alter table public.account_devices add column if not exists custom_name boolean not null default false;

-- Build 51: wie kijkt er nu (max. 6 tegelijk) en kijkgeschiedenis van het account (7 dagen).
alter table public.account_devices add column if not exists signed_in_at timestamptz;
create table if not exists public.account_streams (
  user_id      uuid not null references auth.users(id) on delete cascade,
  device_id    text not null,
  profile_id   text,
  profile_name text,
  title        text,
  kind         text,
  content_id   text,
  log_id       bigint,
  started_at   timestamptz not null default now(),
  last_ping    timestamptz not null default now(),
  primary key (user_id, device_id)
);
alter table public.account_streams enable row level security;
revoke all on public.account_streams from anon, authenticated;
create table if not exists public.account_watch_log (
  id           bigserial primary key,
  user_id      uuid not null references auth.users(id) on delete cascade,
  device_id    text,
  device_name  text,
  platform     text,
  profile_id   text,
  profile_name text,
  title        text,
  kind         text,
  content_id   text,
  started_at   timestamptz not null default now(),
  ended_at     timestamptz not null default now()
);
create index if not exists account_watch_log_user_idx on public.account_watch_log (user_id, started_at desc);
alter table public.account_watch_log enable row level security;
revoke all on public.account_watch_log from anon, authenticated;

-- Wachtwoord gewijzigd: overal uitloggen. Alle sessies vervallen en alle gekoppelde apparaten worden ontkoppeld;
-- de apps zien bij hun volgende controle (heartbeat) dat ze verwijderd zijn en gaan naar het inlogscherm.
create or replace function public.bingr_on_password_change() returns trigger
language plpgsql security definer set search_path = public, auth as $$
begin
  if new.encrypted_password is distinct from old.encrypted_password then
    delete from auth.sessions where user_id = new.id;
    delete from public.account_devices where user_id = new.id;
    delete from public.account_streams where user_id = new.id;
  end if;
  return new;
end $$;
drop trigger if exists bingr_password_change on auth.users;
create trigger bingr_password_change after update of encrypted_password on auth.users
  for each row execute function public.bingr_on_password_change();

-- Build 60: limieten atomair (gelijktijdige aanvragen kunnen de grens niet meer overschrijden), opruimen en groottegrenzen.
-- Alle functies hieronder zijn alleen voor de Edge Function (service role).
create index if not exists account_watch_log_started_idx on public.account_watch_log (started_at);
create index if not exists account_streams_ping_idx on public.account_streams (last_ping);

-- Profielenlijst begrenzen (512 KB); not valid = bestaande rijen worden niet opnieuw gecontroleerd.
alter table public.account_data drop constraint if exists account_data_profiles_size;
alter table public.account_data add constraint account_data_profiles_size check (octet_length(profiles::text) <= 524288) not valid;

-- build 95: groottegrens voor account_data als trigger (de apps schrijven hier rechtstreeks via PostgREST/RLS). Geldt ook
-- voor jsonb-kolommen die er later bij komen: profiles max. 512 KB, elke andere JSON-waarde (object/lijst) max. 2 MB,
-- de hele rij max. 8 MB. Te groot -> fout 54000 "account_data_too_large". Idempotent (create or replace + drop trigger).
create or replace function public.bingr_account_data_size() returns trigger
language plpgsql set search_path = public as $$
declare row_j jsonb := to_jsonb(new); k text; v jsonb; lim int;
begin
  if octet_length(row_j::text) > 8 * 1024 * 1024 then
    raise exception 'account_data_too_large' using errcode = '54000', detail = 'row > 8 MB';
  end if;
  for k, v in select * from jsonb_each(row_j) loop
    lim := 2 * 1024 * 1024;
    if k = 'profiles' then lim := 512 * 1024; end if;
    if jsonb_typeof(v) in ('object', 'array') and octet_length(v::text) > lim then
      raise exception 'account_data_too_large' using errcode = '54000', detail = k;
    end if;
  end loop;
  return new;
end $$;
revoke all on function public.bingr_account_data_size() from public, anon, authenticated;
drop trigger if exists bingr_account_data_size on public.account_data;
create trigger bingr_account_data_size before insert or update on public.account_data
  for each row execute function public.bingr_account_data_size();

-- Apparaat registreren met een slot per account: tellen + toevoegen gebeurt in één transactie.
create or replace function public.bingr_register_device(p_user uuid, p_device text, p_name text, p_platform text, p_session uuid, p_limit int)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare cur record; n int;
begin
  perform pg_advisory_xact_lock(hashtextextended('bingr.devices:' || p_user::text, 0));
  select session_id, custom_name into cur from public.account_devices where user_id = p_user and device_id = p_device;
  if not found then
    select count(*) into n from public.account_devices where user_id = p_user;
    if n >= p_limit then return jsonb_build_object('ok', false, 'error', 'device_limit'); end if;
    insert into public.account_devices (user_id, device_id, name, platform, session_id, signed_in_at)
    values (p_user, p_device, p_name, p_platform, p_session, now());
    return jsonb_build_object('ok', true);
  end if;
  -- zelfde apparaat opnieuw ingelogd: oude sessie intrekken als die anders is
  if cur.session_id is not null and p_session is not null and cur.session_id <> p_session then
    delete from auth.sessions where id = cur.session_id;
  end if;
  update public.account_devices set
    platform = p_platform,
    session_id = coalesce(p_session, session_id),
    last_seen_at = now(),
    signed_in_at = case when p_session is not null and cur.session_id is distinct from p_session then now() else signed_in_at end,
    name = case when custom_name then name else p_name end
  where user_id = p_user and device_id = p_device;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.bingr_register_device(uuid, text, text, text, uuid, int) from public, anon, authenticated;
grant execute on function public.bingr_register_device(uuid, text, text, text, uuid, int) to service_role;

-- Stream starten met een slot per account: verlopen streams weg, tellen, geschiedenis en stream in één transactie.
create or replace function public.bingr_stream_start(p_user uuid, p_device text, p_profile_id text, p_profile_name text,
  p_title text, p_kind text, p_content_id text, p_limit int, p_ttl_seconds int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int; old_log bigint; dev_name text; dev_platform text; new_log bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended('bingr.streams:' || p_user::text, 0));
  delete from public.account_streams where user_id = p_user and last_ping < now() - make_interval(secs => p_ttl_seconds);
  select count(*) into n from public.account_streams where user_id = p_user and device_id <> p_device;
  if n >= p_limit then return jsonb_build_object('ok', false, 'error', 'stream_limit'); end if;
  -- lopende stream op dit apparaat afsluiten in de geschiedenis
  select log_id into old_log from public.account_streams where user_id = p_user and device_id = p_device;
  if old_log is not null then update public.account_watch_log set ended_at = now() where id = old_log and user_id = p_user; end if;
  select name, platform into dev_name, dev_platform from public.account_devices where user_id = p_user and device_id = p_device;
  insert into public.account_watch_log (user_id, device_id, device_name, platform, profile_id, profile_name, title, kind, content_id)
  values (p_user, p_device, dev_name, dev_platform, p_profile_id, p_profile_name, p_title, p_kind, p_content_id)
  returning id into new_log;
  insert into public.account_streams (user_id, device_id, profile_id, profile_name, title, kind, content_id, log_id, started_at, last_ping)
  values (p_user, p_device, p_profile_id, p_profile_name, p_title, p_kind, p_content_id, new_log, now(), now())
  on conflict (user_id, device_id) do update set profile_id = excluded.profile_id, profile_name = excluded.profile_name,
    title = excluded.title, kind = excluded.kind, content_id = excluded.content_id, log_id = excluded.log_id,
    started_at = excluded.started_at, last_ping = excluded.last_ping;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int) from public, anon, authenticated;
grant execute on function public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int) to service_role;

-- (bingr_cleanup: één definitie, verderop, na alle tabellen die hij opruimt; build 235)

-- Build 62: appversie per apparaat, berichten, webproxy-limiet en beheer.
alter table public.account_devices add column if not exists app_version text;
alter table public.account_devices add column if not exists os_version text;

-- Eén rij per account per dag dat het account actief was (register_device/heartbeat); voor de statistieken.
create table if not exists public.account_logins (
  user_id uuid not null references auth.users(id) on delete cascade,
  day     date not null default (now() at time zone 'utc')::date,
  primary key (user_id, day)
);
create index if not exists account_logins_day_idx on public.account_logins (day);
alter table public.account_logins enable row level security;
revoke all on public.account_logins from anon, authenticated;

-- Register_device krijgt app_version/os_version (oude handtekening eerst weg, anders is de aanroep dubbelzinnig).
drop function if exists public.bingr_register_device(uuid, text, text, text, uuid, int);
create or replace function public.bingr_register_device(p_user uuid, p_device text, p_name text, p_platform text, p_session uuid, p_limit int,
  p_app_version text default null, p_os_version text default null)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare cur record; n int;
begin
  perform pg_advisory_xact_lock(hashtextextended('bingr.devices:' || p_user::text, 0));
  insert into public.account_logins (user_id) values (p_user) on conflict do nothing;
  select session_id, custom_name into cur from public.account_devices where user_id = p_user and device_id = p_device;
  if not found then
    select count(*) into n from public.account_devices where user_id = p_user;
    if n >= p_limit then return jsonb_build_object('ok', false, 'error', 'device_limit'); end if;
    insert into public.account_devices (user_id, device_id, name, platform, session_id, signed_in_at, app_version, os_version)
    values (p_user, p_device, p_name, p_platform, p_session, now(), p_app_version, p_os_version);
    return jsonb_build_object('ok', true);
  end if;
  -- zelfde apparaat opnieuw ingelogd: oude sessie intrekken als die anders is
  if cur.session_id is not null and p_session is not null and cur.session_id <> p_session then
    delete from auth.sessions where id = cur.session_id;
  end if;
  update public.account_devices set
    platform = p_platform,
    session_id = coalesce(p_session, session_id),
    last_seen_at = now(),
    signed_in_at = case when p_session is not null and cur.session_id is distinct from p_session then now() else signed_in_at end,
    name = case when custom_name then name else p_name end,
    app_version = coalesce(p_app_version, app_version),
    os_version = coalesce(p_os_version, os_version)
  where user_id = p_user and device_id = p_device;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.bingr_register_device(uuid, text, text, text, uuid, int, text, text) from public, anon, authenticated;
grant execute on function public.bingr_register_device(uuid, text, text, text, uuid, int, text, text) to service_role;

-- Eigen naam bij het koppelen (bingr.online/koppelen): approve bewaart de naam bij de code; bij het goedkeuren (poll) komt hij
-- in device_pending_names en register_device van dat apparaat (zelfde soort, binnen 15 minuten) neemt hem over met
-- custom_name = true. Alleen de functie device-auth (service role) leest en schrijft hierin.
alter table public.device_codes add column if not exists name text;
create table if not exists public.device_pending_names (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  kind       text not null default 'other',
  name       text not null,
  created_at timestamptz not null default now()
);
create index if not exists device_pending_names_user_idx on public.device_pending_names (user_id, kind, created_at);
alter table public.device_pending_names enable row level security;
revoke all on public.device_pending_names from anon, authenticated;

-- Beheer: de tabellen announcements, account_email_prefs, admin_login_attempts en admin_audit en de functies bingr_admin_*
-- horen bij dit gedeelde schema, maar worden gebruikt door de Edge Function admin in de (sinds build 97 openbare) repo LRvdLinden/bingr-beheer
-- (beheer.bingr.online). device-auth leest announcements sinds build 117 niet meer (berichten alleen als pushmelding).
-- Berichten van de beheerder aan alle gebruikers (in de apps één keer getoond; eventueel ook per e-mail).
create table if not exists public.announcements (
  id            uuid primary key default gen_random_uuid(),
  title_nl      text not null,
  body_nl       text not null,
  title_en      text not null default '',
  body_en       text not null default '',
  created_at    timestamptz not null default now(),
  expires_at    timestamptz,
  email         boolean not null default false,
  email_total   int not null default 0,
  email_sent    int not null default 0,
  email_failed  int not null default 0,
  email_cursor  uuid,
  email_done_at timestamptz
);
create index if not exists announcements_created_idx on public.announcements (created_at desc);
alter table public.announcements enable row level security;
revoke all on public.announcements from anon, authenticated;

-- Afmelden voor e-mails van Bingr (berichten); accountmails (bevestigen, wachtwoord) gaan altijd.
create table if not exists public.account_email_prefs (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  email_opt_out boolean not null default false,
  updated_at    timestamptz not null default now()
);
alter table public.account_email_prefs enable row level security;
revoke all on public.account_email_prefs from anon, authenticated;

-- Beheer: mislukte inlogpogingen per IP en een logboek van acties.
create table if not exists public.admin_login_attempts (
  ip           text primary key,
  failures     int not null default 0,
  window_start timestamptz not null default now(),
  locked_until timestamptz
);
alter table public.admin_login_attempts enable row level security;
revoke all on public.admin_login_attempts from anon, authenticated;
create table if not exists public.admin_audit (
  id          bigserial primary key,
  action      text not null,
  target_user uuid,
  detail      jsonb,
  ip          text,
  created_at  timestamptz not null default now()
);
create index if not exists admin_audit_created_idx on public.admin_audit (created_at desc);

-- Verzendlogboek (beheer, tab Verzonden): elke mail die de functies via _shared/mail.ts `transport(bron)` versturen, zonder inhoud.
-- Alleen de service role leest en schrijft; 90 dagen bewaard (bingr_status_cleanup). Nieuwsbrief en mailings staan er niet in.
create table if not exists public.mail_log (
  id        bigserial primary key,
  at        timestamptz not null default now(),
  source    text not null default 'overig',
  to_addr   text not null,
  subject   text not null default '',
  ok        boolean not null,
  error     text not null default ''
);
create index if not exists mail_log_at_idx on public.mail_log (at desc);
create index if not exists mail_log_to_idx on public.mail_log (to_addr);
alter table public.mail_log enable row level security;
revoke all on public.mail_log from anon, authenticated;

alter table public.admin_audit enable row level security;
revoke all on public.admin_audit from anon, authenticated;

-- Beheer: blokkades van accounts (functie admin in bingr-beheer). De inlogblokkade zelf is de ban van het auth-account
-- (banned_until); deze tabel bewaart reden, einddatum en geschiedenis. until = null: onbepaalde tijd. Een blokkade
-- eindigt door opheffen (lifted_by 'beheer'), door een nieuwe blokkade ('vervangen') of vanzelf na until ('verlopen',
-- bijgewerkt bij het lezen). Gaat mee als het account wordt verwijderd.
create table if not exists public.account_blocks (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  reason      text not null,
  until       timestamptz,
  notified    boolean not null default false,
  created_at  timestamptz not null default now(),
  created_by  text not null default 'beheer',
  lifted_at   timestamptz,
  lifted_by   text
);
create index if not exists account_blocks_user_idx on public.account_blocks (user_id, created_at desc);
create index if not exists account_blocks_active_idx on public.account_blocks (user_id) where lifted_at is null;
alter table public.account_blocks enable row level security;
revoke all on public.account_blocks from anon, authenticated;

-- verlopen blokkades afsluiten (lui: bij het lezen in het beheer)
create or replace function public.bingr_blocks_expire() returns void
language sql security definer set search_path = public as $$
  update public.account_blocks set lifted_at = until, lifted_by = 'verlopen'
  where lifted_at is null and until is not null and until <= now();
$$;
-- alle sessies van een account intrekken. NIET gebruiken bij blokkeren (sinds build 83): dan blijven de sessies bestaan,
-- zodat vernieuwen door de ban de fout user_banned geeft en de apps de melding "geblokkeerd" tonen (docs/ACCOUNT.md).
-- Blijft beschikbaar voor het beheer (bijv. alle apparaten uitloggen zonder blokkade).
create or replace function public.bingr_revoke_user_sessions(p_user uuid) returns int
language plpgsql security definer set search_path = auth, public as $$
declare n int;
begin
  delete from auth.sessions where user_id = p_user;
  get diagnostics n = row_count;
  delete from public.account_streams where user_id = p_user;
  return n;
end $$;
revoke all on function public.bingr_blocks_expire() from public, anon, authenticated;
revoke all on function public.bingr_revoke_user_sessions(uuid) from public, anon, authenticated;
grant execute on function public.bingr_blocks_expire() to service_role;
grant execute on function public.bingr_revoke_user_sessions(uuid) to service_role;

-- Tellers voor limieten (webproxy): per sleutel per minuut.
create table if not exists public.rate_limits (
  key    text not null,
  bucket timestamptz not null,
  hits   int not null default 0,
  primary key (key, bucket)
);
alter table public.rate_limits enable row level security;
revoke all on public.rate_limits from anon, authenticated;

-- build 95: optioneel venster in seconden (p_window, standaard 60 = per minuut zoals vroeger). De functie support rekende
-- met "per uur" maar telde per minuut. Een venster langer dan een minuut slaat het EINDE van het venster op als bucket:
-- bingr_cleanup ruimt buckets 10 minuten na de bucket-tijd op, zo blijft een lopend uurvenster staan. De oude versie met
-- twee argumenten eerst weg (anders zijn er twee versies en is een aanroep met twee argumenten dubbelzinnig).
drop function if exists public.bingr_rate_hit(text, int);
create or replace function public.bingr_rate_hit(p_key text, p_max int, p_window int default 60) returns boolean
language plpgsql security definer set search_path = public as $$
declare n int; w int := greatest(coalesce(p_window, 60), 1); b timestamptz;
begin
  if w = 60 then b := date_trunc('minute', now());
  else b := to_timestamp(floor(extract(epoch from now()) / w) * w + case when w > 60 then w else 0 end);
  end if;
  insert into public.rate_limits (key, bucket, hits) values (p_key, b, 1)
  on conflict (key, bucket) do update set hits = public.rate_limits.hits + 1
  returning hits into n;
  return n <= p_max;
end $$;
revoke all on function public.bingr_rate_hit(text, int, int) from public, anon, authenticated;
grant execute on function public.bingr_rate_hit(text, int, int) to service_role;

-- Security M1/L6: gebruik van de web-proxy per account (aanvragen en bytes per uur), in de database zodat de limiet geldt
-- over alle instanties van de functie heen. De functie web-proxy telt in het geheugen en schrijft in porties
-- (bingr_proxy_usage); terug: aanvragen in het huidige uur en bytes in de laatste 24 uur. Oude rijen van dat account
-- (> 2 dagen) gaan meteen weg. Limieten en noodrem: app_settings.proxy_limits (zie web-proxy/policy.ts).
create table if not exists public.proxy_usage (
  user_id  uuid not null references auth.users(id) on delete cascade,
  bucket   timestamptz not null,
  requests int not null default 0,
  bytes    bigint not null default 0,
  primary key (user_id, bucket)
);
alter table public.proxy_usage enable row level security;
revoke all on public.proxy_usage from anon, authenticated;
create or replace function public.bingr_proxy_usage(p_user uuid, p_requests int, p_bytes bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b timestamptz := date_trunc('hour', now()); r int; nb bigint;
begin
  if p_user is null then return null; end if;
  insert into public.proxy_usage (user_id, bucket, requests, bytes)
  values (p_user, b, greatest(coalesce(p_requests, 0), 0), greatest(coalesce(p_bytes, 0), 0))
  on conflict (user_id, bucket) do update
    set requests = public.proxy_usage.requests + excluded.requests, bytes = public.proxy_usage.bytes + excluded.bytes
  returning requests into r;
  select coalesce(sum(bytes), 0) into nb from public.proxy_usage where user_id = p_user and bucket > b - interval '24 hours';
  delete from public.proxy_usage where user_id = p_user and bucket < b - interval '2 days';
  return jsonb_build_object('requests_hour', r, 'bytes_day', nb);
end $$;
revoke all on function public.bingr_proxy_usage(uuid, int, bigint) from public, anon, authenticated;
grant execute on function public.bingr_proxy_usage(uuid, int, bigint) to service_role;

-- build 95: globale teller voor beheer-inlogpogingen (alle IP's samen), los van de teller per IP. Elke poging is een
-- rij; die wordt nooit teruggezet als een IP geblokkeerd raakt (vroeger zette dat failures op 0, waardoor een geblokkeerd
-- IP niet meer meetelde voor de globale grens). Meer dan 60 pogingen in een uur = alles 15 min dicht (admin_login_lock).
create table if not exists public.admin_login_events (
  id         bigserial primary key,
  ip         text not null,
  created_at timestamptz not null default now()
);
create index if not exists admin_login_events_created_idx on public.admin_login_events (created_at);
alter table public.admin_login_events enable row level security;
revoke all on public.admin_login_events from anon, authenticated;
-- build 95: één rij (id = 1) met de globale blokkade; ook het slot waarop alle pogingen na elkaar gaan (for update)
create table if not exists public.admin_login_lock (
  id           int primary key default 1 check (id = 1),
  locked_until timestamptz
);
alter table public.admin_login_lock enable row level security;
revoke all on public.admin_login_lock from anon, authenticated;
insert into public.admin_login_lock (id) values (1) on conflict do nothing;

-- build 95: één atomaire stap vóór de wachtwoordcontrole. Telt de poging alvast als fout (per IP en globaal) en zegt of
-- hij door mag; gelukt daarna = bingr_admin_result(ip, true) zet het IP terug. Alle pogingen gaan via de rij in
-- admin_login_lock na elkaar, dus parallelle verzoeken kunnen de grenzen niet omzeilen.
-- Per IP: 5 pogingen per 15 min; de 5e zet de blokkade van 15 min meteen (gaat die 5e goed, dan vervalt hij weer).
-- Globaal: meer dan 60 pogingen in het laatste uur (sinds het einde van de vorige globale blokkade) = alles 15 min dicht.
create or replace function public.bingr_admin_attempt(p_ip text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g timestamptz; r public.admin_login_attempts%rowtype; total int;
begin
  insert into public.admin_login_lock (id) values (1) on conflict do nothing;
  select locked_until into g from public.admin_login_lock where id = 1 for update;
  if g is not null and g > now() then
    return jsonb_build_object('allowed', false, 'locked', true, 'retry_after', ceil(extract(epoch from g - now())));
  end if;
  insert into public.admin_login_attempts (ip, failures, window_start) values (p_ip, 0, now()) on conflict (ip) do nothing;
  select * into r from public.admin_login_attempts where ip = p_ip for update;
  if r.locked_until is not null and r.locked_until > now() then
    return jsonb_build_object('allowed', false, 'locked', true, 'retry_after', ceil(extract(epoch from r.locked_until - now())));
  end if;
  if r.window_start < now() - interval '15 minutes' or r.locked_until is not null then
    r.failures := 0; r.window_start := now();
  end if;
  delete from public.admin_login_events where created_at < now() - interval '1 day';
  select count(*) into total from public.admin_login_events
  where created_at > greatest(now() - interval '1 hour', coalesce(g, '-infinity'::timestamptz));
  if total >= 60 then
    update public.admin_login_lock set locked_until = now() + interval '15 minutes' where id = 1;
    return jsonb_build_object('allowed', false, 'locked', true, 'retry_after', 900);
  end if;
  insert into public.admin_login_events (ip) values (p_ip);
  update public.admin_login_attempts set failures = r.failures + 1, window_start = r.window_start,
    locked_until = case when r.failures + 1 >= 5 then now() + interval '15 minutes' else null end
  where ip = p_ip;
  return jsonb_build_object('allowed', true, 'locked', false);
end $$;
revoke all on function public.bingr_admin_attempt(text) from public, anon, authenticated;
grant execute on function public.bingr_admin_attempt(text) to service_role;

-- Beheer-login: is dit IP (of alles samen, bij een aanval van veel IP's) geblokkeerd?
-- build 95: alleen nog voor een oudere functie `admin`; de nieuwe gebruikt bingr_admin_attempt. Kijkt nu ook naar de
-- globale blokkade en de globale teller (admin_login_events), die niet terugspringt als een IP geblokkeerd raakt.
create or replace function public.bingr_admin_gate(p_ip text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare until_ts timestamptz; g timestamptz; total int;
begin
  select locked_until into g from public.admin_login_lock where id = 1;
  if g is not null and g > now() then
    return jsonb_build_object('locked', true, 'retry_after', ceil(extract(epoch from g - now())));
  end if;
  select locked_until into until_ts from public.admin_login_attempts where ip = p_ip;
  if until_ts is not null and until_ts > now() then
    return jsonb_build_object('locked', true, 'retry_after', ceil(extract(epoch from until_ts - now())));
  end if;
  select count(*) into total from public.admin_login_events
  where created_at > greatest(now() - interval '1 hour', coalesce(g, '-infinity'::timestamptz));
  if total >= 60 then
    update public.admin_login_lock set locked_until = now() + interval '15 minutes' where id = 1;
    return jsonb_build_object('locked', true, 'retry_after', 900);
  end if;
  return jsonb_build_object('locked', false);
end $$;
-- Resultaat van een poging: na 5 fouten binnen 15 min is het IP 15 min geblokkeerd; gelukt = teller weg.
-- build 95: gelukt haalt ook de laatste globale poging van dit IP weg; mislukt (alleen nog van een oudere functie
-- `admin`) telt ook globaal mee, en de blokkade zet failures niet meer op 0.
create or replace function public.bingr_admin_result(p_ip text, p_ok boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_ok then
    delete from public.admin_login_attempts where ip = p_ip;
    delete from public.admin_login_events where id = (select max(id) from public.admin_login_events where ip = p_ip);
    return;
  end if;
  insert into public.admin_login_events (ip) values (p_ip);
  insert into public.admin_login_attempts as a (ip, failures, window_start) values (p_ip, 1, now())
  on conflict (ip) do update set
    failures = case when a.window_start < now() - interval '15 minutes' or a.locked_until is not null then 1 else a.failures + 1 end,
    window_start = case when a.window_start < now() - interval '15 minutes' or a.locked_until is not null then now() else a.window_start end,
    locked_until = null;
  update public.admin_login_attempts set locked_until = now() + interval '15 minutes'
  where ip = p_ip and failures >= 5;
end $$;
revoke all on function public.bingr_admin_gate(text) from public, anon, authenticated;
revoke all on function public.bingr_admin_result(text, boolean) from public, anon, authenticated;
grant execute on function public.bingr_admin_gate(text) to service_role;
grant execute on function public.bingr_admin_result(text, boolean) to service_role;

-- Inlogs per dag uit het auth-logboek (als dat bestaat en gevuld wordt), anders leeg.
create or replace function public.bingr_audit_logins(p_days int) returns table(day date, n bigint)
language plpgsql security definer set search_path = public, auth as $$
begin
  if to_regclass('auth.audit_log_entries') is null then return; end if;
  return query execute
    'select (created_at at time zone ''utc'')::date, count(*) from auth.audit_log_entries
      where created_at > now() - make_interval(days => $1) and payload->>''action'' = ''login'' group by 1'
    using p_days;
exception when others then return;
end $$;
revoke all on function public.bingr_audit_logins(int) from public, anon, authenticated;
grant execute on function public.bingr_audit_logins(int) to service_role;

-- Statistieken voor het beheer-dashboard (functie admin, repo bingr-beheer).
create or replace function public.bingr_admin_stats() returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare res jsonb; days jsonb; audit_total bigint; acc jsonb;
begin
  perform public.bingr_blocks_expire();
  select coalesce(sum(n), 0) into audit_total from public.bingr_audit_logins(30);
  -- build 197: accounts per `access` (bingr_admin_access), voor de tegels Gratis (oud account, nog gratis) en Geen plan
  select coalesce(jsonb_object_agg(t.a, t.n), '{}'::jsonb) into acc from (select public.bingr_admin_access(u.id) ->> 'access' as a, count(*) as n from auth.users u group by 1) t;
  with d as (select generate_series((now() at time zone 'utc')::date - 29, (now() at time zone 'utc')::date, interval '1 day')::date as day),
  nu as (select (created_at at time zone 'utc')::date as day, count(*) n from auth.users where created_at > now() - interval '31 days' group by 1),
  al as (select day, count(*) n from public.account_logins where day > (now() at time zone 'utc')::date - 31 group by 1),
  au as (select * from public.bingr_audit_logins(31))
  select jsonb_agg(jsonb_build_object('day', d.day, 'new_users', coalesce(nu.n, 0), 'active_users', coalesce(al.n, 0),
           'signins', case when audit_total > 0 then coalesce(au.n, 0) else coalesce(al.n, 0) end) order by d.day)
  into days from d left join nu on nu.day = d.day left join al on al.day = d.day left join au on au.day = d.day;
  res := jsonb_build_object(
    'total_users', (select count(*) from auth.users),
    'confirmed_users', (select count(*) from auth.users where email_confirmed_at is not null),
    'new_users_7d', (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'active_today', (select count(*) from public.account_logins where day = (now() at time zone 'utc')::date),
    'active_30d', (select count(distinct user_id) from public.account_logins where day > (now() at time zone 'utc')::date - 30),
    'devices_total', (select count(*) from public.account_devices),
    'watching_now', (select count(*) from public.account_streams where last_ping > now() - interval '90 seconds'),
    'opted_out', (select count(*) from public.account_email_prefs where email_opt_out),
    'blocked_users', (select count(distinct user_id) from public.account_blocks where lifted_at is null),
    -- abonnementen: geen rij = gratis (account_plans staat onderaan dit bestand)
    'plan_lifetime', (select count(*) from public.account_plans p join auth.users u on u.id = p.user_id where p.plan = 'lifetime'),
    'plan_free', (select count(*) from auth.users u where not exists (select 1 from public.account_plans p where p.user_id = u.id and p.plan = 'lifetime')),
    'access_free', coalesce((acc ->> 'free')::bigint, 0), 'access_no_plan', coalesce((acc ->> 'no_plan')::bigint, 0),
    'plan_custom', (select count(*) from public.account_plans p where p.max_streams is not null or p.max_devices is not null),
    -- build 133: aankopen (Stripe). Omzet = som van de betaalde aankopen (terugbetaald en chargeback tellen niet mee), in centen
    'purchases_paid', (select count(*) from public.billing_purchases where status = 'paid'),
    'purchases_refunded', (select count(*) from public.billing_purchases where status in ('refunded', 'disputed')),
    'purchases_7d', (select count(*) from public.billing_purchases where status = 'paid' and paid_at > now() - interval '7 days'),
    -- Omzet Apple (App Store Connect): website uit billing_purchases (Stripe), Apple uit apple_sales_daily (verkopen −
    -- terugbetalingen, omgerekend naar EUR); purchases_apple = Apple-aankopen die via apple_verify aan een account hangen
    'revenue_cents', (select coalesce(sum(amount), 0) from public.billing_purchases where status = 'paid' and currency = 'eur' and provider = 'stripe')
                     + (select (public.bingr_apple_sales_total()->>'cents')::bigint),
    -- build 167: per betaalroute (stripe = website, apple = in-app aankoop); betaald, aantal en omzet in eurocent
    'revenue_by_provider', (select coalesce(jsonb_object_agg(k, jsonb_build_object('count', c, 'cents', g)), '{}'::jsonb) from (
       select coalesce(provider, 'stripe') k, count(*) c, coalesce(sum(amount) filter (where currency = 'eur'), 0) g
         from public.billing_purchases where status = 'paid' and provider = 'stripe' group by 1
       union all
       select 'apple', (t->>'count')::bigint, (t->>'cents')::bigint from (select public.bingr_apple_sales_total() t) a
        where (t->>'count')::bigint <> 0 or (t->>'cents')::bigint <> 0) x),
    'purchases_apple', (select count(*) from public.billing_purchases where status = 'paid' and provider = 'apple'),
    'apple_sales_through', (select value->>'through' from public.app_settings where key = 'apple_sales_status'),
    'purchases_unclaimed', (select count(*) from public.billing_purchases where status = 'paid' and user_id is null and user_deleted_at is null and claimed_at is null),
    'signins_source', case when audit_total > 0 then 'audit' else 'activity' end,
    'days', coalesce(days, '[]'::jsonb),
    'platforms', coalesce((select jsonb_agg(jsonb_build_object('platform', platform, 'devices', n) order by n desc)
       from (select coalesce(nullif(platform, ''), '?') platform, count(*) n from public.account_devices
             where last_seen_at > now() - interval '30 days' group by 1) p), '[]'::jsonb),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('platform', platform, 'app_version', app_version, 'devices', n) order by n desc)
       from (select coalesce(nullif(platform, ''), '?') platform, coalesce(app_version, '?') app_version, count(*) n
             from public.account_devices where last_seen_at > now() - interval '30 days' group by 1, 2) v), '[]'::jsonb)
  );
  return res;
end $$;
revoke all on function public.bingr_admin_stats() from public, anon, authenticated;
grant execute on function public.bingr_admin_stats() to service_role;

-- Gebruikers (hoofdaccounts), nieuwste eerst, zoeken op begin van het e-mailadres, de voornaam, de achternaam of
-- "voornaam achternaam" (user_metadata first_name / last_name; beheer). De functie admin maskeert de e-mail.
-- p_filter: '' = alle, 'blocked' = alleen geblokkeerde accounts, 'free' / 'lifetime' = abonnement, 'custom' = eigen limieten,
-- 'sandbox' (build 193) = toegang uit de Apple-sandbox. Per account ook `sandbox` (boolean) en bovenaan `sandbox_total`.
drop function if exists public.bingr_admin_users(text, int, int);
-- Filter van de gebruikerslijst (beheer). account_plans staat onderaan dit bestand (plpgsql controleert dat pas bij het uitvoeren).
create or replace function public.bingr_admin_user_match(p_user uuid, p_filter text) returns boolean
language plpgsql stable security definer set search_path = public, auth as $$
begin
  return case coalesce(p_filter, '')
    when 'blocked' then exists (select 1 from public.account_blocks b where b.user_id = p_user and b.lifted_at is null)
    when 'lifetime' then exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
    when 'free' then not exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
    when 'custom' then exists (select 1 from public.account_plans p where p.user_id = p_user and (p.max_streams is not null or p.max_devices is not null))
    -- build 193: toegang uit de Apple-sandbox (gemerkte Lifetime of testabonnement die nu geldt)
    when 'sandbox' then exists (select 1 from public.account_plans p where p.user_id = p_user and p.sandbox and p.plan = 'lifetime'
                                 and (p.source is distinct from 'purchase' or p.premium_until is null or p.premium_until > now()))
    else true end;
end $$;
revoke all on function public.bingr_admin_user_match(uuid, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_user_match(uuid, text) to service_role;
-- Zoeken in de gebruikerslijst (beheer): p_pat is de ge-escapete zoekterm + '%' (begin van). Zonder zoekterm alleen accounts
-- met een e-mailadres, zoals vroeger; met zoekterm ook op naam (ilike, zelfde escaping): het begin van een woord in
-- "voornaam achternaam", dus de voornaam, de achternaam (ook "vries" in "de Vries") en de combinatie ("jan de v").
create or replace function public.bingr_admin_user_search(p_email text, p_meta jsonb, p_q text, p_pat text) returns boolean
language sql immutable set search_path = public as $$
  select lower(p_email) like p_pat or (coalesce(p_q, '') <> '' and
    (' ' || btrim(regexp_replace(coalesce(p_meta->>'first_name', '') || ' ' || coalesce(p_meta->>'last_name', ''), '\s+', ' ', 'g')))
      ilike ('% ' || p_pat))
$$;
revoke all on function public.bingr_admin_user_search(text, jsonb, text, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_user_search(text, jsonb, text, text) to service_role;
create or replace function public.bingr_admin_users(p_search text, p_limit int, p_offset int, p_filter text default '') returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare q text := lower(coalesce(p_search, ''));
  pat text := replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  f text := coalesce(p_filter, '');
begin
  perform public.bingr_blocks_expire();
  return jsonb_build_object(
    'total', (select count(*) from auth.users u where public.bingr_admin_user_search(u.email, u.raw_user_meta_data, q, pat) and public.bingr_admin_user_match(u.id, f)),
    'blocked_total', (select count(distinct user_id) from public.account_blocks where lifted_at is null),
    'lifetime_total', (select count(*) from public.account_plans p join auth.users u on u.id = p.user_id where p.plan = 'lifetime'),
    'free_total', (select count(*) from auth.users u where not exists (select 1 from public.account_plans p where p.user_id = u.id and p.plan = 'lifetime')),
    'sandbox_total', (select count(*) from auth.users u where public.bingr_admin_user_match(u.id, 'sandbox')),
    -- build 194: aantal accounts per `access` (zie bingr_admin_access)
    'access_totals', '{"free": 0, "no_plan": 0}'::jsonb || coalesce((select jsonb_object_agg(t.a, t.n) from (select public.bingr_admin_access(u.id) ->> 'access' as a, count(*) as n
      from auth.users u group by 1) t), '{}'::jsonb),
    'items', coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.created_at desc) from (
      select u.id, u.email, u.created_at, u.last_sign_in_at, u.email_confirmed_at is not null as confirmed,
        nullif(btrim(u.raw_user_meta_data->>'first_name'), '') as first_name, nullif(btrim(u.raw_user_meta_data->>'last_name'), '') as last_name,
        (select count(*) from public.account_devices d where d.user_id = u.id) as device_count,
        (select coalesce(jsonb_agg(distinct d.platform), '[]'::jsonb) from public.account_devices d where d.user_id = u.id) as platforms,
        (select coalesce(jsonb_agg(distinct d.app_version), '[]'::jsonb) from public.account_devices d where d.user_id = u.id and d.app_version is not null) as app_versions,
        (select max(d.last_seen_at) from public.account_devices d where d.user_id = u.id) as last_seen_at,
        coalesce((select public.bingr_profile_count(a) from public.account_data a where a.user_id = u.id), 0) as profile_count,
        coalesce((select p.email_opt_out from public.account_email_prefs p where p.user_id = u.id), false) as email_opt_out,
        (select jsonb_build_object('until', b.until, 'created_at', b.created_at) from public.account_blocks b
          where b.user_id = u.id and b.lifted_at is null order by b.created_at desc limit 1) as blocked,
        (coalesce((select jsonb_build_object('plan', p.plan, 'max_streams', p.max_streams, 'max_devices', p.max_devices, 'source', p.source)
          from public.account_plans p where p.user_id = u.id), jsonb_build_object('plan', 'free'))
          || coalesce(public.bingr_admin_purchase(u.id), '{}'::jsonb)) as plan,
        public.bingr_admin_user_match(u.id, 'sandbox') as sandbox,
        (select p.premium_until from public.account_plans p where p.user_id = u.id and p.sandbox and p.source = 'purchase') as sandbox_until,
        ac.j ->> 'access' as access, (ac.j ->> 'access_trial')::boolean as access_trial, ac.j ->> 'access_provider' as access_provider,
        (ac.j ->> 'access_until')::timestamptz as access_until, (ac.j ->> 'access_test')::boolean as access_test, ac.j ->> 'access_extra' as access_extra
      from auth.users u cross join lateral public.bingr_admin_access(u.id) as ac(j)
      where public.bingr_admin_user_search(u.email, u.raw_user_meta_data, q, pat) and public.bingr_admin_user_match(u.id, f)
      order by u.created_at desc limit least(greatest(p_limit, 1), 100) offset greatest(p_offset, 0)) x), '[]'::jsonb)
  );
end $$;
revoke all on function public.bingr_admin_users(text, int, int, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_users(text, int, int, text) to service_role;

create or replace function public.bingr_admin_user(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare u record; acc jsonb;
begin
  perform public.bingr_blocks_expire();
  acc := public.bingr_admin_access(p_id);
  select id, email, created_at, last_sign_in_at, email_confirmed_at, banned_until, raw_user_meta_data->>'lang' as lang,
    nullif(btrim(raw_user_meta_data->>'first_name'), '') as first_name, nullif(btrim(raw_user_meta_data->>'last_name'), '') as last_name
    into u from auth.users where id = p_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', u.id, 'email', u.email, 'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at,
    'confirmed', u.email_confirmed_at is not null, 'lang', u.lang, 'banned_until', u.banned_until,
    'first_name', u.first_name, 'last_name', u.last_name,
    'block', (select jsonb_build_object('id', b.id, 'reason', b.reason, 'until', b.until, 'created_at', b.created_at, 'notified', b.notified)
      from public.account_blocks b where b.user_id = u.id and b.lifted_at is null order by b.created_at desc limit 1),
    'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'reason', b.reason, 'until', b.until, 'created_at', b.created_at,
        'notified', b.notified, 'lifted_at', b.lifted_at, 'lifted_by', b.lifted_by) order by b.created_at desc)
      from (select * from public.account_blocks where user_id = u.id order by created_at desc limit 20) b), '[]'::jsonb),
    'profile_count', coalesce((select public.bingr_profile_count(a) from public.account_data a where a.user_id = u.id), 0),
    'email_opt_out', coalesce((select p.email_opt_out from public.account_email_prefs p where p.user_id = u.id), false),
    'plan', coalesce((select jsonb_build_object('plan', p.plan, 'max_streams', p.max_streams, 'max_devices', p.max_devices, 'source', p.source,
        'note', p.note, 'granted_by', p.granted_by, 'created_at', p.created_at, 'updated_at', p.updated_at)
      from public.account_plans p where p.user_id = u.id), jsonb_build_object('plan', 'free'))
      || coalesce(public.bingr_admin_purchase(u.id), '{}'::jsonb),
    -- build 193: toegang uit de Apple-sandbox (zie account_plans.sandbox); sandbox_until = einde van een tijdelijke sandbox-Lifetime
    'sandbox', public.bingr_admin_user_match(u.id, 'sandbox'),
    'sandbox_until', (select p.premium_until from public.account_plans p where p.user_id = u.id and p.sandbox and p.source = 'purchase'),
    -- build 194: wat het account precies heeft (zie bingr_admin_access)
    'access', acc ->> 'access', 'access_trial', (acc ->> 'access_trial')::boolean, 'access_provider', acc ->> 'access_provider',
    'access_until', (acc ->> 'access_until')::timestamptz, 'access_test', (acc ->> 'access_test')::boolean, 'access_extra', acc ->> 'access_extra',
    -- build 133: aankopen van dit account (Stripe), nieuwste eerst; zonder Stripe-id's of betaalgegevens
    'purchases', coalesce((select jsonb_agg(jsonb_build_object('created_at', b.created_at, 'paid_at', b.paid_at, 'amount', b.amount,
        'currency', b.currency, 'status', b.status, 'refunded_at', b.refunded_at, 'provider', b.provider, 'claimed_at', b.claimed_at) order by b.created_at desc)
      from (select * from public.billing_purchases where user_id = u.id order by created_at desc limit 10) b), '[]'::jsonb),
    'watching_now', (select count(*) from public.account_streams s where s.user_id = u.id and s.last_ping > now() - interval '90 seconds'),
    -- build 167: kortingscode en status (bingr_lifetime_code_of, onderaan dit bestand), null = geen code
    'lifetime_code', public.bingr_lifetime_code_of(u.id),
    'active_days_30d', (select count(*) from public.account_logins l where l.user_id = u.id and l.day > (now() at time zone 'utc')::date - 30),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('name', d.name, 'platform', d.platform, 'app_version', d.app_version,
        'os_version', d.os_version, 'created_at', d.created_at, 'last_seen_at', d.last_seen_at) order by d.last_seen_at desc)
      from public.account_devices d where d.user_id = u.id), '[]'::jsonb)
  );
end $$;
revoke all on function public.bingr_admin_user(uuid) from public, anon, authenticated;
grant execute on function public.bingr_admin_user(uuid) to service_role;

-- Bulkmail: de volgende ontvangers claimen (cursor schuift meteen door, dus twee tabbladen versturen nooit dubbel).
-- build 97: verouderd, alleen nog voor een oudere functie admin; de nieuwe gebruikt bingr_announce_take / bingr_announce_mark
-- (onderaan dit bestand), die per ontvanger bijhouden wat verstuurd is.
create or replace function public.bingr_announce_claim(p_id uuid, p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare a record; rows jsonb; last_id uuid;
begin
  select * into a from public.announcements where id = p_id for update;
  if not found or not a.email or a.email_done_at is not null then return jsonb_build_object('items', '[]'::jsonb, 'done', true); end if;
  select jsonb_agg(jsonb_build_object('id', r.id, 'email', r.email, 'lang', r.lang) order by r.id), max(r.id::text)::uuid into rows, last_id from (
    select u.id, u.email, u.raw_user_meta_data->>'lang' as lang from auth.users u
    where u.email is not null and u.email_confirmed_at is not null
      and (a.email_cursor is null or u.id > a.email_cursor)
      and not exists (select 1 from public.account_email_prefs p where p.user_id = u.id and p.email_opt_out)
    order by u.id limit greatest(least(p_batch, 100), 1)) r;
  if rows is null then
    update public.announcements set email_done_at = now() where id = p_id;
    return jsonb_build_object('items', '[]'::jsonb, 'done', true);
  end if;
  update public.announcements set email_cursor = last_id where id = p_id;
  return jsonb_build_object('items', rows, 'done', false);
end $$;
create or replace function public.bingr_announce_report(p_id uuid, p_sent int, p_failed int) returns jsonb
language sql security definer set search_path = public as $$
  update public.announcements set email_sent = email_sent + p_sent, email_failed = email_failed + p_failed where id = p_id
  returning jsonb_build_object('email_total', email_total, 'email_sent', email_sent, 'email_failed', email_failed, 'done', email_done_at is not null);
$$;
create or replace function public.bingr_email_recipients() returns int
language sql security definer set search_path = public, auth as $$
  select count(*)::int from auth.users u where u.email is not null and u.email_confirmed_at is not null
    and not exists (select 1 from public.account_email_prefs p where p.user_id = u.id and p.email_opt_out);
$$;
revoke all on function public.bingr_announce_claim(uuid, int) from public, anon, authenticated;
revoke all on function public.bingr_announce_report(uuid, int, int) from public, anon, authenticated;
revoke all on function public.bingr_email_recipients() from public, anon, authenticated;
grant execute on function public.bingr_announce_claim(uuid, int) to service_role;
grant execute on function public.bingr_announce_report(uuid, int, int) to service_role;
grant execute on function public.bingr_email_recipients() to service_role;

-- (bingr_cleanup: één definitie, verderop, na alle tabellen die hij opruimt; build 235)

-- ============================================================================================================
-- Statuspagina (bingr.online/status) en de tab Status in het beheer. Alleen de Edge Function `status` (service role)
-- leest en schrijft hierin. Monitors worden één keer klaargezet (on conflict do nothing): wijzigingen uit het beheer
-- blijven bij een nieuwe deploy staan; een verwijderde standaardmonitor komt wel terug (uitzetten kan altijd).
create table if not exists public.status_monitors (
  id              text primary key,
  name_nl         text not null,
  name_en         text not null,
  grp             text not null default 'website',
  kind            text not null default 'http',
  target          text not null default '',
  keyword         text,
  interval_min    int  not null default 5,
  public          boolean not null default true,
  enabled         boolean not null default true,
  builtin         boolean not null default false,
  sort            int  not null default 100,
  created_at      timestamptz not null default now(),
  last_checked_at timestamptz,
  last_state      text,
  last_ms         int,
  last_error      text,
  fail_streak     int not null default 0,
  ok_streak       int not null default 0
);
alter table public.status_monitors enable row level security;
revoke all on public.status_monitors from anon, authenticated;
do $$ begin
  alter table public.status_monitors add constraint status_monitors_grp_chk check (grp in ('server', 'website', 'apps'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.status_monitors add constraint status_monitors_interval_chk check (interval_min between 1 and 1440);
exception when duplicate_object then null; end $$;

insert into public.status_monitors (id, name_nl, name_en, grp, kind, target, keyword, interval_min, public, builtin, sort) values
  ('auth',       'Accounts & inloggen',          'Accounts & sign-in',           'server',  'auth',        '',                                       null,         5,  true,  true, 10),
  ('db',         'Database',                     'Database',                     'server',  'db',          '',                                       null,         5,  true,  true, 20),
  ('api',        'API apps',                     'App API',                      'server',  'fn',          'device-auth',                            null,         5,  true,  true, 30),
  ('proxy',      'Webspeler-doorgifte',          'Web player relay',             'server',  'fn',          'web-proxy',                              null,         5,  true,  true, 40),
  ('storage',    'Opslag (profielfoto''s)',      'Storage (profile photos)',     'server',  'storage',     'avatars',                                null,         5,  false, true, 50),
  ('smtp',       'E-mail (SMTP)',                'Email (SMTP)',                 'server',  'smtp',        '',                                       null,         5,  true,  true, 60),
  ('site',       'Website',                      'Website',                      'website', 'http',        'https://bingr.online/',                  'data-build', 5,  true,  true, 10),
  ('site-web',   'Webspeler',                    'Web player',                   'website', 'http',        'https://bingr.online/web/',              null,         5,  true,  true, 20),
  ('site-log',   'Changelog',                    'Changelog',                    'website', 'http',        'https://bingr.online/changelog/',        null,         5,  true,  true, 30),
  ('site-link',  'Tv koppelen',                  'TV linking',                   'website', 'http',        'https://bingr.online/koppelen/',         null,         5,  true,  true, 40),
  ('site-acc',   'Mijn Bingr',                   'My Bingr',                     'website', 'http',        'https://bingr.online/account/',          null,         5,  true,  true, 50),
  ('tls',        'TLS-certificaat',              'TLS certificate',              'website', 'tls',         'bingr.online',                           null,         60, true,  true, 60),
  ('apk',        'Android',                      'Android',                      'apps',    'build',       'android',                                null,         15, true,  true, 10),
  ('apple',      'Apple (iOS, iPadOS, tvOS, macOS)', 'Apple (iOS, iPadOS, tvOS, macOS)', 'apps',    'gh_workflow', 'LRvdLinden/iptv-ios-appletv|build.yml|main', null,     15, true,  true, 30),
  ('devices',    'Actieve apparaten',            'Active devices',               'apps',    'devices',     '',                                       null,         5,  false, true, 90)
on conflict (id) do nothing;
-- downloads staan sinds build 69 in bingr-beheer/versions (niet meer als GitHub-release)
update public.status_monitors set target = replace(target, 'LRvdLinden/bingr-android|', 'LRvdLinden/bingr-beheer|') where kind = 'gh_asset' and target like 'LRvdLinden/bingr-android|%';
-- build 107: pakketten staan niet meer op GitHub maar in de afgesloten opslag van beheer.bingr.online (dl.php);
-- de downloadmonitors controleren die opslag (soort build, doel = platform)
update public.status_monitors
   set kind = 'build',
       target = case when target like '%.apk' then 'android' when target like '%.wgt' then 'tizen' when target like '%.zip' then 'apple' else target end
 where kind = 'gh_asset';

create table if not exists public.status_checks (
  id          bigserial primary key,
  monitor_id  text not null references public.status_monitors(id) on delete cascade,
  at          timestamptz not null default now(),
  ok          boolean not null,
  state       text not null default 'up',        -- up | degraded | down (een losse fout = degraded, bevestigd = down)
  status_code int,
  ms          int,
  error       text,
  detail      text
);
create index if not exists status_checks_monitor_at_idx on public.status_checks (monitor_id, at desc);
create index if not exists status_checks_at_idx on public.status_checks (at);
alter table public.status_checks enable row level security;
revoke all on public.status_checks from anon, authenticated;

-- Dagtotalen (Nederlandse tijd) voor de 90-dagenbalk en uptime over 7/30/90 dagen; bijgewerkt door een trigger.
create table if not exists public.status_daily (
  monitor_id  text not null references public.status_monitors(id) on delete cascade,
  day         date not null,
  n           int not null default 0,
  n_degraded  int not null default 0,
  n_down      int not null default 0,
  ms_sum      bigint not null default 0,
  ms_n        int not null default 0,
  primary key (monitor_id, day)
);
alter table public.status_daily enable row level security;
revoke all on public.status_daily from anon, authenticated;

create or replace function public.bingr_status_rollup() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.status_daily as d (monitor_id, day, n, n_degraded, n_down, ms_sum, ms_n)
  values (new.monitor_id, (new.at at time zone 'Europe/Amsterdam')::date, 1,
          (new.state = 'degraded')::int, (new.state = 'down')::int, coalesce(new.ms, 0), (new.ms is not null)::int)
  on conflict (monitor_id, day) do update set
    n = d.n + 1, n_degraded = d.n_degraded + excluded.n_degraded, n_down = d.n_down + excluded.n_down,
    ms_sum = d.ms_sum + excluded.ms_sum, ms_n = d.ms_n + excluded.ms_n;
  return new;
end $$;
drop trigger if exists status_checks_rollup on public.status_checks;
create trigger status_checks_rollup after insert on public.status_checks for each row execute function public.bingr_status_rollup();

create table if not exists public.status_incidents (
  id          bigserial primary key,
  monitor_id  text not null references public.status_monitors(id) on delete cascade,
  started_at  timestamptz not null default now(),
  ended_at    timestamptz,
  cause       text
);
-- per monitor hooguit één open storing (ook als twee controles tegelijk lopen)
create unique index if not exists status_incidents_open_idx on public.status_incidents (monitor_id) where ended_at is null;
create index if not exists status_incidents_started_idx on public.status_incidents (started_at desc);
alter table public.status_incidents enable row level security;
revoke all on public.status_incidents from anon, authenticated;

-- Eén controle tegelijk: een run claimt het slot voor 90 s.
create table if not exists public.status_runner (
  id            int primary key default 1,
  running_until timestamptz not null default 'epoch',
  last_run_at   timestamptz,
  last_source   text
);
insert into public.status_runner (id) values (1) on conflict (id) do nothing;
alter table public.status_runner enable row level security;
revoke all on public.status_runner from anon, authenticated;

create or replace function public.bingr_status_lock(p_source text) returns boolean
language plpgsql security definer set search_path = public as $$
declare got int;
begin
  update public.status_runner set running_until = now() + interval '90 seconds', last_run_at = now(), last_source = left(p_source, 20)
  where id = 1 and running_until < now();
  get diagnostics got = row_count;
  return got > 0;
end $$;
create or replace function public.bingr_status_unlock() returns void
language sql security definer set search_path = public as $$
  update public.status_runner set running_until = 'epoch' where id = 1;
$$;

-- Alles wat de statuspagina nodig heeft in één jsonb (geen limiet van 1000 rijen zoals bij gewone REST).
create or replace function public.bingr_status_data(p_days int) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'today', (now() at time zone 'Europe/Amsterdam')::date,
    'daily', coalesce((select jsonb_agg(jsonb_build_object('m', monitor_id, 'd', day, 'n', n, 'g', n_degraded, 'x', n_down,
               'ms', case when ms_n > 0 then round(ms_sum::numeric / ms_n) end) order by monitor_id, day)
             from public.status_daily where day > (now() at time zone 'Europe/Amsterdam')::date - p_days), '[]'::jsonb),
    'last24', coalesce((select jsonb_agg(jsonb_build_object('m', monitor_id, 'n', n, 'x', x, 'ms', ms))
             from (select monitor_id, count(*) n, count(*) filter (where state = 'down') x, round(avg(ms)) ms
                   from public.status_checks where at > now() - interval '24 hours' group by monitor_id) t), '[]'::jsonb),
    'incidents', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'm', monitor_id, 'started_at', started_at,
               'ended_at', ended_at, 'cause', cause) order by started_at desc)
             from public.status_incidents where started_at > now() - make_interval(days => p_days) or ended_at is null), '[]'::jsonb)
  );
$$;

-- Actieve apparaten per platform (laatste 15 minuten), alleen voor het beheer.
create or replace function public.bingr_status_devices() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('platform', platform, 'devices', n) order by n desc), '[]'::jsonb)
  from (select coalesce(nullif(platform, ''), '?') platform, count(*) n from public.account_devices
        where last_seen_at > now() - interval '15 minutes' group by 1) p;
$$;

-- Planning (pg_cron): bestaat de taak, en hoe ging de laatste uitvoering. Werkt ook zonder pg_cron (dan null).
create or replace function public.bingr_status_cron() returns jsonb
language plpgsql security definer set search_path = public as $$
declare res jsonb;
begin
  execute $q$
    select jsonb_build_object('active', j.active, 'schedule', j.schedule,
      'last_run', (select jsonb_build_object('start', d.start_time, 'status', d.status) from cron.job_run_details d
                   where d.jobid = j.jobid order by d.start_time desc limit 1))
    from cron.job j where j.jobname = 'bingr-status' limit 1 $q$ into res;
  return res;
exception when others then
  return null;
end $$;

-- Opruimen: ruwe controles 90 dagen, dagtotalen 400 dagen, afgesloten storingen 1 jaar.
create or replace function public.bingr_status_cleanup() returns void
language sql security definer set search_path = public as $$
  delete from public.status_checks where at < now() - interval '90 days';
  delete from public.status_daily where day < (now() at time zone 'Europe/Amsterdam')::date - 400;
  delete from public.status_incidents where ended_at is not null and ended_at < now() - interval '1 year';
  delete from public.mail_log where at < now() - interval '90 days';
$$;
revoke all on function public.bingr_status_lock(text) from public, anon, authenticated;
revoke all on function public.bingr_status_unlock() from public, anon, authenticated;
revoke all on function public.bingr_status_data(int) from public, anon, authenticated;
revoke all on function public.bingr_status_devices() from public, anon, authenticated;
revoke all on function public.bingr_status_cron() from public, anon, authenticated;
revoke all on function public.bingr_status_cleanup() from public, anon, authenticated;
revoke all on function public.bingr_status_rollup() from public, anon, authenticated;
grant execute on function public.bingr_status_lock(text) to service_role;
grant execute on function public.bingr_status_unlock() to service_role;
grant execute on function public.bingr_status_data(int) to service_role;
grant execute on function public.bingr_status_devices() to service_role;
grant execute on function public.bingr_status_cron() to service_role;
grant execute on function public.bingr_status_cleanup() to service_role;

-- Planning: pg_cron + pg_net (de taak zelf, met het geheim, zet de Backend-workflow klaar; nooit in de repo).
do $$ begin
  execute 'create extension if not exists pg_cron with schema pg_catalog';
  execute 'create extension if not exists pg_net with schema extensions';
exception when others then
  raise notice 'pg_cron/pg_net niet beschikbaar: %', sqlerrm;
end $$;

-- ============================================================================================================
-- Build 68: kijkstatistieken (zoals Trakt). De server telt de kijktijd zelf op uit stream_start/ping/stop:
-- per account, profiel, lokale dag (tijdzone van de app), soort (movie | episode | live) en titel (item_key).
-- Alleen de Edge Function device-auth (service role) leest en schrijft hierin. Bewaard: 400 dagen.
alter table public.account_streams add column if not exists series_id text;
alter table public.account_streams add column if not exists series_title text;
alter table public.account_streams add column if not exists tz text;
alter table public.account_streams add column if not exists last_accounted_at timestamptz;
-- build 146: titels versleuteld. device-auth rekent soort, sleutel en weergavenaam zelf uit (device-auth/watch.ts, zelfde
-- regels als bingr_stats_item) en geeft ze mee; stat_sealed = true betekent: title/series_title/profile_name zijn `enc1:…`
-- en stat_kind/stat_key/stat_title gelden (stat_key van een titel = 'h:<HMAC>', stat_title versleuteld).
alter table public.account_streams add column if not exists stat_sealed boolean not null default false;
alter table public.account_streams add column if not exists stat_kind text;
alter table public.account_streams add column if not exists stat_key text;
alter table public.account_streams add column if not exists stat_title text;

create table if not exists public.account_watch_stats (
  user_id      uuid not null references auth.users(id) on delete cascade,
  profile_id   text not null default '',            -- '' = onbekend profiel (oude apps zonder profile_id)
  profile_name text,
  day          date not null,                       -- lokale dag in de tijdzone van de app (tz), anders Europe/Amsterdam
  kind         text not null,                       -- movie | episode | live (catchup telt als live)
  item_key     text not null,                       -- movie: content_id; episode: series_id (of 't:<serietitel>'); live: content_id van de zender
  title        text,                                -- filmtitel, serietitel of zendernaam
  episodes     text[] not null default '{}',        -- episode: unieke content_id's van afleveringen (max. 500)
  minutes      numeric not null default 0,
  plays        int not null default 0,
  updated_at   timestamptz not null default now(),
  primary key (user_id, profile_id, day, kind, item_key)
);
create index if not exists account_watch_stats_user_day_idx on public.account_watch_stats (user_id, day);
create index if not exists account_watch_stats_day_idx on public.account_watch_stats (day);
alter table public.account_watch_stats enable row level security;
revoke all on public.account_watch_stats from anon, authenticated;

-- Eenmalige stappen (zoals het vullen van de statistieken uit de bestaande kijkgeschiedenis).
create table if not exists public.bingr_migrations (
  name    text primary key,
  done_at timestamptz not null default now()
);
alter table public.bingr_migrations enable row level security;
revoke all on public.bingr_migrations from anon, authenticated;

-- Welke titel telt een stream: soort, sleutel en weergavenaam. Oude apps sturen geen series_id: dan de serietitel uit de
-- streamtitel ("Serie · S1:E2 · Naam", "Serie S01E02", "Serie - S1E2") met sleutel 't:<serietitel in kleine letters>'.
-- Live: de zendernaam vóór " · " (de apps zetten het programma erachter). Onbekende soort = niet tellen (kind null).
-- >>> unittest stats-item
create or replace function public.bingr_stats_item(p_kind text, p_content_id text, p_series_id text, p_series_title text, p_title text)
returns table(kind text, item_key text, title text)
language plpgsql immutable set search_path = public as $$
declare k text := lower(btrim(coalesce(p_kind, ''))); t text := btrim(coalesce(p_title, ''));
        cid text := nullif(btrim(coalesce(p_content_id, '')), ''); base text; pre text;
begin
  base := btrim(split_part(t, ' · ', 1));
  if k in ('live', 'catchup', 'channel') then kind := 'live';
  elsif k in ('episode', 'series') then kind := 'episode';
  elsif k in ('movie', 'vod') then kind := 'movie';
  else kind := null; item_key := null; title := null; return next; return;
  end if;
  if kind = 'episode' then
    pre := btrim(regexp_replace(base, '\s*[-–:|]?\s*S\d{1,3}\s*[:.]?\s*E\d{1,4}\M.*$', '', 'i'));
    pre := btrim(regexp_replace(pre, '\s*[-–:|·]+$', ''));
    if pre = '' then pre := base; end if;
    title := coalesce(nullif(btrim(coalesce(p_series_title, '')), ''), nullif(pre, ''));
    item_key := coalesce(nullif(btrim(coalesce(p_series_id, '')), ''), case when title is not null then 't:' || lower(title) end, cid);
  else
    title := nullif(base, '');
    item_key := coalesce(cid, case when title is not null then 't:' || lower(title) end);
  end if;
  title := left(title, 200); item_key := left(item_key, 200);
  return next;
end $$;
-- <<< unittest stats-item

-- Lokale dag in een tijdzone; een onbekende tijdzone valt terug op Europe/Amsterdam.
create or replace function public.bingr_local_day(p_tz text, p_at timestamptz default now()) returns date
language plpgsql stable set search_path = public as $$
begin
  return (p_at at time zone coalesce(nullif(p_tz, ''), 'Europe/Amsterdam'))::date;
exception when others then
  return (p_at at time zone 'Europe/Amsterdam')::date;
end $$;

-- Kijktijd van een lopende stream bijschrijven: de tijd sinds het laatst getelde moment (max. p_max_seconds per keer,
-- zodat een gat niet meetelt). Was de stream al verlopen (geen ping binnen p_ttl_seconds), dan alleen tot de laatste ping.
create or replace function public.bingr_stream_account(p_user uuid, p_device text, p_ttl_seconds int default 90, p_max_seconds int default 180)
returns void language plpgsql security definer set search_path = public as $$
declare s record; it record; v_end timestamptz; secs numeric;
begin
  select * into s from public.account_streams where user_id = p_user and device_id = p_device for update;
  if not found then return; end if;
  v_end := case when now() - s.last_ping > make_interval(secs => p_ttl_seconds) then s.last_ping else now() end;
  secs := least(greatest(extract(epoch from v_end - coalesce(s.last_accounted_at, s.started_at)), 0), p_max_seconds);
  update public.account_streams set last_accounted_at = greatest(v_end, coalesce(last_accounted_at, v_end))
  where user_id = p_user and device_id = p_device;
  if secs <= 0 then return; end if;
  if s.stat_sealed then
    select s.stat_kind as kind, s.stat_key as item_key, s.stat_title as title into it;
  else
    select * into it from public.bingr_stats_item(s.kind, s.content_id, s.series_id, s.series_title, s.title);
  end if;
  if it.kind is null or coalesce(it.item_key, '') = '' then return; end if;
  insert into public.account_watch_stats as w (user_id, profile_id, profile_name, day, kind, item_key, title, episodes, minutes, plays)
  values (p_user, coalesce(s.profile_id, ''), s.profile_name, public.bingr_local_day(s.tz, v_end), it.kind, it.item_key, it.title,
          case when it.kind = 'episode' and s.content_id is not null then array[left(s.content_id, 200)] else '{}'::text[] end, secs / 60.0, 0)
  on conflict (user_id, profile_id, day, kind, item_key) do update set
    minutes = w.minutes + excluded.minutes,
    title = coalesce(excluded.title, w.title),
    profile_name = coalesce(excluded.profile_name, w.profile_name),
    episodes = case when cardinality(excluded.episodes) = 0 or excluded.episodes[1] = any(w.episodes) or cardinality(w.episodes) >= 500
                    then w.episodes else w.episodes || excluded.episodes end,
    updated_at = now();
end $$;
revoke all on function public.bingr_stream_account(uuid, text, int, int) from public, anon, authenticated;
grant execute on function public.bingr_stream_account(uuid, text, int, int) to service_role;

-- stream_start met series_id, series_title en tz: eerst de lopende stream op dit apparaat bijschrijven,
-- dan zoals voorheen (limiet, geschiedenis), en één weergave (plays) voor de nieuwe titel.
-- build 146: p_sealed = true -> p_title, p_series_title, p_profile_name en p_device_name zijn versleuteld (`enc1:…`) en
-- p_stat_kind/p_stat_key/p_stat_title zijn de uitkomst van bingr_stats_item (uitgerekend door device-auth, watch.ts).
drop function if exists public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int);
drop function if exists public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int, text, text, text);
-- build 235: de oude handtekening (17 argumenten, zonder p_stale_seconds) wordt vervangen; oude aanroepers laten het argument weg
-- en krijgen de standaardwaarde (null = zoals voorheen), dus er is nooit een overload (PostgREST zou die niet kunnen kiezen).
drop function if exists public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int, text, text, text, boolean, text, text, text, text);
create or replace function public.bingr_stream_start(p_user uuid, p_device text, p_profile_id text, p_profile_name text,
  p_title text, p_kind text, p_content_id text, p_limit int, p_ttl_seconds int,
  p_series_id text default null, p_series_title text default null, p_tz text default null,
  p_sealed boolean default false, p_stat_kind text default null, p_stat_key text default null, p_stat_title text default null,
  p_device_name text default null, p_stale_seconds int default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int; total int; excess int; old_log bigint; dev_name text; dev_platform text; new_log bigint; it record; s record;
begin
  perform pg_advisory_xact_lock(hashtextextended('bingr.streams:' || p_user::text, 0));
  perform public.bingr_stream_account(p_user, p_device, p_ttl_seconds);
  delete from public.account_streams where user_id = p_user and last_ping < now() - make_interval(secs => p_ttl_seconds);
  -- build 235: "waarschijnlijk stuk": een stream van een ander apparaat van dit account waarvan de laatste ping ouder is dan
  -- p_stale_seconds (standaard null = uit; de functie device-auth geeft 45, 1,5 x het pingelinterval van 30 s) telt niet meer mee
  -- voor de limiet. Alleen zoveel van die streams worden weggehaald als nodig is om deze start te laten slagen (oudste
  -- eerst); de kijktijd wordt tot hun laatste ping bijgeschreven en het apparaat krijgt bij zijn volgende stream_ping
  -- {stopped:true, reason:"stopped_remotely"} en moet opnieuw stream_start doen, waarbij de limiet dan weer volledig geldt.
  -- Streams met een verse ping tellen altijd mee: gelijktijdig kijken kan de limiet dus nooit omzeilen.
  if p_stale_seconds is not null and p_stale_seconds >= 30 and p_stale_seconds < p_ttl_seconds then
    select count(*) filter (where last_ping >= now() - make_interval(secs => p_stale_seconds)), count(*) into n, total
      from public.account_streams where user_id = p_user and device_id <> p_device;
    if n >= p_limit then return jsonb_build_object('ok', false, 'error', 'stream_limit'); end if;
    excess := total - (p_limit - 1);
    if excess > 0 then
      for s in select device_id, log_id, last_ping from public.account_streams
               where user_id = p_user and device_id <> p_device and last_ping < now() - make_interval(secs => p_stale_seconds)
               order by last_ping asc limit excess loop
        perform public.bingr_stream_account(p_user, s.device_id, p_stale_seconds);
        if s.log_id is not null then update public.account_watch_log set ended_at = s.last_ping where id = s.log_id and user_id = p_user; end if;
        delete from public.account_streams where user_id = p_user and device_id = s.device_id;
        insert into public.account_stream_stops (user_id, device_id, by_device, stopped_at) values (p_user, s.device_id, p_device, now())
          on conflict (user_id, device_id) do update set by_device = excluded.by_device, stopped_at = excluded.stopped_at;
      end loop;
    end if;
  end if;
  select count(*) into n from public.account_streams where user_id = p_user and device_id <> p_device;
  if n >= p_limit then return jsonb_build_object('ok', false, 'error', 'stream_limit'); end if;
  -- lopende stream op dit apparaat afsluiten in de geschiedenis
  select log_id into old_log from public.account_streams where user_id = p_user and device_id = p_device;
  if old_log is not null then update public.account_watch_log set ended_at = now() where id = old_log and user_id = p_user; end if;
  select name, platform into dev_name, dev_platform from public.account_devices where user_id = p_user and device_id = p_device;
  if coalesce(p_sealed, false) then dev_name := p_device_name; end if;
  insert into public.account_watch_log (user_id, device_id, device_name, platform, profile_id, profile_name, title, kind, content_id)
  values (p_user, p_device, dev_name, dev_platform, p_profile_id, p_profile_name, p_title, p_kind, p_content_id)
  returning id into new_log;
  insert into public.account_streams (user_id, device_id, profile_id, profile_name, title, kind, content_id, log_id, started_at, last_ping,
    series_id, series_title, tz, last_accounted_at, stat_sealed, stat_kind, stat_key, stat_title)
  values (p_user, p_device, p_profile_id, p_profile_name, p_title, p_kind, p_content_id, new_log, now(), now(),
    p_series_id, p_series_title, p_tz, now(), coalesce(p_sealed, false), p_stat_kind, p_stat_key, p_stat_title)
  on conflict (user_id, device_id) do update set profile_id = excluded.profile_id, profile_name = excluded.profile_name,
    title = excluded.title, kind = excluded.kind, content_id = excluded.content_id, log_id = excluded.log_id,
    started_at = excluded.started_at, last_ping = excluded.last_ping, series_id = excluded.series_id,
    series_title = excluded.series_title, tz = excluded.tz, last_accounted_at = excluded.last_accounted_at,
    stat_sealed = excluded.stat_sealed, stat_kind = excluded.stat_kind, stat_key = excluded.stat_key, stat_title = excluded.stat_title;
  if coalesce(p_sealed, false) then
    select p_stat_kind as kind, p_stat_key as item_key, p_stat_title as title into it;
  else
    select * into it from public.bingr_stats_item(p_kind, p_content_id, p_series_id, p_series_title, p_title);
  end if;
  if it.kind is not null and coalesce(it.item_key, '') <> '' then
    insert into public.account_watch_stats as w (user_id, profile_id, profile_name, day, kind, item_key, title, plays)
    values (p_user, coalesce(p_profile_id, ''), p_profile_name, public.bingr_local_day(p_tz), it.kind, it.item_key, it.title, 1)
    on conflict (user_id, profile_id, day, kind, item_key) do update set plays = w.plays + 1,
      title = coalesce(excluded.title, w.title), profile_name = coalesce(excluded.profile_name, w.profile_name), updated_at = now();
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int, text, text, text, boolean, text, text, text, text, int) from public, anon, authenticated;
grant execute on function public.bingr_stream_start(uuid, text, text, text, text, text, text, int, int, text, text, text, boolean, text, text, text, text, int) to service_role;

-- build 235: stream_stop in één transactie met hetzelfde slot per account als stream_start: kijktijd bijschrijven, geschiedenis
-- afsluiten en de stream weghalen. Idempotent: zonder lopende stream is het een no-op ({ok:true, was_active:false}). Met p_by
-- (een ander apparaat van hetzelfde account dat stopt) komt de markering "gestopt op een ander apparaat" erbij.
create or replace function public.bingr_stream_stop(p_user uuid, p_device text, p_ttl_seconds int default 90, p_by text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cur record;
begin
  perform pg_advisory_xact_lock(hashtextextended('bingr.streams:' || p_user::text, 0));
  select device_id, log_id into cur from public.account_streams where user_id = p_user and device_id = p_device;
  if not found then return jsonb_build_object('ok', true, 'was_active', false); end if;
  if cur.log_id is not null then update public.account_watch_log set ended_at = now() where id = cur.log_id and user_id = p_user; end if;
  perform public.bingr_stream_account(p_user, p_device, p_ttl_seconds);
  delete from public.account_streams where user_id = p_user and device_id = p_device;
  if coalesce(p_by, '') <> '' and p_by <> p_device then
    insert into public.account_stream_stops (user_id, device_id, by_device, stopped_at) values (p_user, p_device, p_by, now())
      on conflict (user_id, device_id) do update set by_device = excluded.by_device, stopped_at = excluded.stopped_at;
  end if;
  return jsonb_build_object('ok', true, 'was_active', true);
end $$;
revoke all on function public.bingr_stream_stop(uuid, text, int, text) from public, anon, authenticated;
grant execute on function public.bingr_stream_stop(uuid, text, int, text) to service_role;

-- Statistieken voor een periode (p_from t/m p_to, lokale dagen), voor één profiel of alle (p_profile null).
-- Per dag of per maand (p_by_month) en per soort; titels (top 50 per soort) en tellers; minuten per profiel.
create or replace function public.bingr_watch_stats(p_user uuid, p_profile text, p_from date, p_to date, p_by_month boolean)
returns jsonb language sql stable security definer set search_path = public as $$
  with r as (
    select * from public.account_watch_stats
    where user_id = p_user and day between p_from and p_to and (p_profile is null or profile_id = p_profile)
  ), ep as (
    select r.kind, r.item_key, count(distinct e) n from r, unnest(r.episodes) e group by 1, 2
  ), items as (
    select r.kind, r.item_key, (array_agg(r.title order by r.updated_at desc) filter (where r.title is not null))[1] as title,
      sum(r.minutes) as minutes, sum(r.plays) as plays, coalesce(max(ep.n), 0) as episodes
    from r left join ep on ep.kind = r.kind and ep.item_key = r.item_key group by 1, 2
  )
  select jsonb_build_object(
    'buckets', coalesce((select jsonb_agg(jsonb_build_object('key', key, 'kind', kind, 'minutes', m)) from (
        select case when p_by_month then to_char(day, 'YYYY-MM') else to_char(day, 'YYYY-MM-DD') end as key, kind, sum(minutes) as m
        from r group by 1, 2) b), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'item_key', item_key, 'title', title, 'minutes', minutes,
        'plays', plays, 'episodes', episodes)) from (
        select *, row_number() over (partition by kind order by minutes desc, item_key) as rn from items where minutes >= 1) x where rn <= 50), '[]'::jsonb),
    'counts', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'items', n, 'episodes', e)) from (
        select kind, count(*) as n, sum(episodes) as e from items where minutes >= 1 group by kind) c), '[]'::jsonb),
    'profiles', coalesce((select jsonb_agg(jsonb_build_object('profile_id', profile_id, 'profile_name', profile_name, 'minutes', m)) from (
        select profile_id, (array_agg(profile_name order by updated_at desc) filter (where profile_name is not null))[1] as profile_name, sum(minutes) as m
        from r group by 1) p), '[]'::jsonb),
    'since', (select min(day) from public.account_watch_stats where user_id = p_user and (p_profile is null or profile_id = p_profile))
  );
$$;
revoke all on function public.bingr_watch_stats(uuid, text, date, date, boolean) from public, anon, authenticated;
grant execute on function public.bingr_watch_stats(uuid, text, date, date, boolean) to service_role;
revoke all on function public.bingr_stats_item(text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.bingr_local_day(text, timestamptz) from public, anon, authenticated;
grant execute on function public.bingr_stats_item(text, text, text, text, text) to service_role;
grant execute on function public.bingr_local_day(text, timestamptz) to service_role;

-- Eenmalig: statistieken vullen uit de bestaande kijkgeschiedenis (max. 8 dagen, Nederlandse tijd, best effort).
-- Lopende streams tellen daarna verder vanaf hun laatste ping, zodat niets dubbel telt.
do $$ begin
  if not exists (select 1 from public.bingr_migrations where name = 'watch_stats_seed_68') then
    insert into public.account_watch_stats (user_id, profile_id, profile_name, day, kind, item_key, title, episodes, minutes, plays)
    select l.user_id, coalesce(l.profile_id, ''), max(l.profile_name), (l.started_at at time zone 'Europe/Amsterdam')::date,
      it.kind, it.item_key, max(it.title),
      case when it.kind = 'episode' then coalesce((array_agg(distinct left(l.content_id, 200)) filter (where l.content_id is not null))[1:500], '{}'::text[]) else '{}'::text[] end,
      sum(least(greatest(extract(epoch from l.ended_at - l.started_at), 0), 6 * 3600)) / 60.0, count(*)
    from public.account_watch_log l
    cross join lateral public.bingr_stats_item(l.kind, l.content_id, null, null, l.title) it
    where it.kind is not null and coalesce(it.item_key, '') <> ''
    group by l.user_id, coalesce(l.profile_id, ''), (l.started_at at time zone 'Europe/Amsterdam')::date, it.kind, it.item_key
    on conflict do nothing;
    update public.account_streams set last_accounted_at = coalesce(last_accounted_at, last_ping);
    insert into public.bingr_migrations (name) values ('watch_stats_seed_68');
  end if;
end $$;

-- ============================================================================================================
-- Maandaggregatie voor de maandrecap "Jouw maand op Bingr" (docs/NEWSLETTER.md, sectie Maandrecap; docs/ACCOUNT.md,
-- "watch_month"). Per account, profiel, lokale maand (tijdzone van de app), soort (movie | episode | live) en titel
-- (item_key, zelfde sleutel als account_watch_stats): aantal keer, minuten, unieke afleveringen, eerste en laatste keer en
-- de streamtitel van die eerste en laatste keer (first_label / last_label, versleuteld zoals account_streams.title, bv.
-- "Serie · S1:E2 · Naam"; alleen de functie newsletter ontsleutelt ze). Bijgewerkt door een trigger op account_watch_stats,
-- dus direct bij stream_start / stream_ping / stream_stop (niet pas bij het opruimen). account_watch_log (8 dagen) is niet
-- nodig. tmdb_id / poster / backdrop vult de functie newsletter (TMDB) in. Bewaard: 13 maanden (bingr_cleanup).
-- Alleen voor Lifetime-accounts (de recap hoort bij de statistieken): voor Gratis schrijft de trigger niets. Wordt een account
-- Lifetime, dan begint de aggregatie op dat moment, aangevuld met de laatste 8 dagen (trigger op account_plans, zie het blok
-- van de maandrecap). Gaat een account terug naar Gratis, dan blijft wat er is staan tot de 13 maanden voorbij zijn.
-- Alleen de service role; RLS zonder policies.
-- >>> unittest watch-month
create table if not exists public.watch_month (
  user_id     uuid not null references auth.users(id) on delete cascade,
  profile_id  text not null default '',
  month       text not null check (month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  kind        text not null check (kind in ('movie', 'episode', 'live')),
  item_key    text not null,
  title       text,                                  -- versleuteld (enc1:), zoals account_watch_stats.title
  plays       int not null default 0,
  minutes     numeric not null default 0,
  episodes    text[] not null default '{}',          -- unieke afleverings-id's (max. 1000)
  first_at    timestamptz not null default now(),
  last_at     timestamptz not null default now(),
  first_label text,                                  -- versleuteld: streamtitel bij de eerste keer
  last_label  text,                                  -- versleuteld: streamtitel bij de laatste keer
  tz          text,                                  -- IANA-tijdzone van de app (laatst gezien)
  tmdb_id     int,
  poster      text,
  backdrop    text,
  approx      boolean not null default false,        -- gevuld uit account_watch_stats (alleen de dag): tijden bij benadering
  updated_at  timestamptz not null default now(),
  primary key (user_id, profile_id, month, kind, item_key)
);
create index if not exists watch_month_month_idx on public.watch_month (month, user_id);
alter table public.watch_month enable row level security;
revoke all on public.watch_month from anon, authenticated;

-- Trigger: elke wijziging van account_watch_stats (insert, update met meer minuten/weergaven/afleveringen) telt het verschil
-- bij de maandrij op; een verwijderde dagrij (statistieken wissen, opruimen na 400 dagen, sleutel versleutelen) wist de
-- maandrij van die titel. Een fout hier stopt het afspelen nooit (alleen een waarschuwing).
create or replace function public.bingr_watch_month_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_month text; d_min numeric; d_plays int; v_eps text[]; v_label text; v_tz text;
begin
  if tg_op = 'DELETE' then
    delete from public.watch_month where user_id = old.user_id and profile_id = old.profile_id
      and month = to_char(old.day, 'YYYY-MM') and kind = old.kind and item_key = old.item_key;
    return old;
  end if;
  v_month := to_char(new.day, 'YYYY-MM');
  -- alleen Lifetime (de recap hoort bij de statistieken); Gratis: niets in watch_month
  if not exists (select 1 from public.account_plans p where p.user_id = new.user_id and p.plan = 'lifetime') then return new; end if;
  if tg_op = 'INSERT' then
    d_min := coalesce(new.minutes, 0); d_plays := coalesce(new.plays, 0); v_eps := coalesce(new.episodes, '{}');
  else
    d_min := coalesce(new.minutes, 0) - coalesce(old.minutes, 0); d_plays := coalesce(new.plays, 0) - coalesce(old.plays, 0);
    v_eps := coalesce(array(select unnest(new.episodes) except select unnest(old.episodes)), '{}');
    if new.day <> old.day or new.item_key <> old.item_key then return new; end if;
  end if;
  if d_min <= 0 and d_plays <= 0 and cardinality(v_eps) = 0 then
    -- alleen de titel veranderd (bv. versleuteld door het onderhoud): meenemen, verder niets
    if tg_op = 'UPDATE' and new.title is distinct from old.title and new.title is not null then
      update public.watch_month set title = new.title where user_id = new.user_id and profile_id = new.profile_id
        and month = v_month and kind = new.kind and item_key = new.item_key;
    end if;
    return new;
  end if;
  -- streamtitel (versleuteld) en tijdzone van de stream die nu voor deze titel loopt
  select s.title, s.tz into v_label, v_tz from public.account_streams s
  where s.user_id = new.user_id and s.stat_key = new.item_key and s.stat_kind = new.kind
  order by s.last_ping desc limit 1;
  if new.kind = 'live' then v_label := null; end if;
  insert into public.watch_month as w (user_id, profile_id, month, kind, item_key, title, plays, minutes, episodes,
    first_at, last_at, first_label, last_label, tz)
  values (new.user_id, new.profile_id, v_month, new.kind, new.item_key, new.title, greatest(d_plays, 0), greatest(d_min, 0),
    v_eps[1:1000], now(), now(), v_label, v_label, nullif(v_tz, ''))
  on conflict (user_id, profile_id, month, kind, item_key) do update set
    title = coalesce(excluded.title, w.title),
    plays = w.plays + excluded.plays,
    minutes = w.minutes + excluded.minutes,
    episodes = case when cardinality(excluded.episodes) = 0 or cardinality(w.episodes) >= 1000 then w.episodes
                    else (select coalesce((array_agg(distinct e))[1:1000], '{}'::text[]) from unnest(w.episodes || excluded.episodes) e) end,
    first_label = coalesce(w.first_label, excluded.first_label),
    last_at = greatest(w.last_at, excluded.last_at),
    last_label = case when excluded.plays > 0 or w.last_label is null then coalesce(excluded.last_label, w.last_label) else w.last_label end,
    tz = coalesce(excluded.tz, w.tz),
    updated_at = now();
  return new;
exception when others then
  raise warning 'watch_month: %', sqlstate;
  return coalesce(new, old);
end $$;
revoke all on function public.bingr_watch_month_sync() from public, anon, authenticated;

drop trigger if exists watch_month_sync on public.account_watch_stats;
create trigger watch_month_sync after insert or update or delete on public.account_watch_stats
  for each row execute function public.bingr_watch_month_sync();

-- Bewaren: 13 maanden (de lopende maand en de 12 maanden ervoor); ouder wordt gewist in bingr_cleanup.
create or replace function public.bingr_watch_month_cutoff(p_at timestamptz default now()) returns text
language sql immutable set search_path = public as $$
  select to_char(date_trunc('month', p_at at time zone 'utc') - interval '12 months', 'YYYY-MM');
$$;
revoke all on function public.bingr_watch_month_cutoff(timestamptz) from public, anon, authenticated;
grant execute on function public.bingr_watch_month_cutoff(timestamptz) to service_role;
-- <<< unittest watch-month

-- (bingr_cleanup: één definitie, verderop, na alle tabellen die hij opruimt; build 235)

-- ============================================================================================================
-- Supporttickets (support.bingr.online). Alleen de Edge Function `support` (service role) leest en schrijft hierin;
-- het beheer (functie admin in bingr-beheer) gaat via `support` met het geheim SUPPORT_ADMIN_SECRET.
-- Ticketnummers beginnen bij 1001 en worden getoond als #1001. Een ticket zonder account is te openen met de
-- geheime link uit de e-mail (access_token); met een Bingr-account ook via "Mijn tickets".
create sequence if not exists public.support_ticket_number_seq start with 1001;
create table if not exists public.support_tickets (
  id               uuid primary key default gen_random_uuid(),
  number           bigint not null unique default nextval('public.support_ticket_number_seq'),
  user_id          uuid references auth.users(id) on delete set null,
  email            text not null,
  name             text not null default '',
  subject          text not null,
  category         text not null default 'overig',
  platform         text,
  app_version      text,
  status           text not null default 'new',
  priority         text not null default 'normal',
  lang             text not null default 'nl',
  access_token     text not null,
  ip_hash          text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  last_reply_at    timestamptz not null default now(),
  last_customer_at timestamptz not null default now(),
  last_support_at  timestamptz,
  admin_seen_at    timestamptz,
  customer_seen_at timestamptz,
  closed_at        timestamptz
);
alter sequence public.support_ticket_number_seq owned by public.support_tickets.number;
create index if not exists support_tickets_status_idx on public.support_tickets (status, last_reply_at desc);
create index if not exists support_tickets_email_idx on public.support_tickets (lower(email));
create index if not exists support_tickets_user_idx on public.support_tickets (user_id);
create index if not exists support_tickets_ip_idx on public.support_tickets (ip_hash, created_at);
create index if not exists support_tickets_created_idx on public.support_tickets (created_at desc);
alter table public.support_tickets enable row level security;
revoke all on public.support_tickets from anon, authenticated;
do $$ begin
  alter table public.support_tickets add constraint support_tickets_status_chk check (status in ('new', 'open', 'pending', 'resolved', 'closed'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.support_tickets add constraint support_tickets_priority_chk check (priority in ('low', 'normal', 'high', 'urgent'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.support_tickets add constraint support_tickets_lang_chk check (lang in ('nl', 'en'));
exception when duplicate_object then null; end $$;

-- Berichten per ticket: customer (klant), support (antwoord, gemaild), note (interne notitie, nooit zichtbaar voor de
-- klant) en event (statuswijziging, body = de nieuwe status).
create table if not exists public.support_messages (
  id          bigserial primary key,
  ticket_id   uuid not null references public.support_tickets(id) on delete cascade,
  author      text not null,
  body        text not null,
  created_at  timestamptz not null default now(),
  email_sent  boolean not null default false,
  email_error text
);
create index if not exists support_messages_ticket_idx on public.support_messages (ticket_id, created_at);
alter table public.support_messages enable row level security;
revoke all on public.support_messages from anon, authenticated;
revoke all on sequence public.support_messages_id_seq from anon, authenticated;
revoke all on sequence public.support_ticket_number_seq from anon, authenticated;
do $$ begin
  alter table public.support_messages add constraint support_messages_author_chk check (author in ('customer', 'support', 'note', 'event'));
exception when duplicate_object then null; end $$;

-- Apparaat bij een ticket (support.bingr.online, ingelogd): het gekozen apparaat uit account_devices (device_id, mag later
-- verdwijnen, dus geen foreign key) met de naam en systeemversie zoals ze bij het aanmaken waren. Zonder account: alleen platform.
alter table public.support_tickets add column if not exists device_id text;
alter table public.support_tickets add column if not exists device_name text;
alter table public.support_tickets add column if not exists os_version text;

-- Supporttickets per e-mail (inbox-import, actie poll_inbox van de functie support): herkomst van een bericht (web =
-- support.bingr.online of de apps, email = per mail binnengekomen, admin = beheer), de Message-ID van de binnengekomen mail
-- (uniek: elke mail maar één keer) en waar hij op antwoordde, en de Message-ID van de mail die wij voor dit bericht verstuurden.
alter table public.support_messages add column if not exists source text;
alter table public.support_messages add column if not exists message_id text;
alter table public.support_messages add column if not exists in_reply_to text;
alter table public.support_messages add column if not exists mail_message_id text;
do $$ begin
  alter table public.support_messages add constraint support_messages_source_chk check (source is null or source in ('web', 'email', 'admin'));
exception when duplicate_object then null; end $$;
create unique index if not exists support_messages_message_id_key on public.support_messages (message_id) where message_id is not null;
create index if not exists support_messages_mail_id_idx on public.support_messages (mail_message_id) where mail_message_id is not null;
-- bestaande berichten: klant via de site, support en notities via het beheer
update public.support_messages set source = case when author = 'customer' then 'web' else 'admin' end
  where source is null and author in ('customer', 'support', 'note');

-- Toestand van de inbox-import (één rij): laatste verwerkte UID per UIDVALIDITY, laatste ronde en fout, en een korte lease
-- (lock_until) zodat de planning en de knop in het beheer nooit tegelijk lopen.
create table if not exists public.support_inbox_state (
  id             int primary key default 1 check (id = 1),
  mailbox        text,
  uidvalidity    bigint,
  last_uid       bigint,
  error_uid      bigint,
  error_count    int not null default 0,
  lock_until     timestamptz,
  last_poll_at   timestamptz,
  last_ok_at     timestamptz,
  last_import_at timestamptz,
  last_error     text,
  last_error_at  timestamptz,
  last_result    jsonb,
  last_source    text,
  updated_at     timestamptz not null default now()
);
insert into public.support_inbox_state (id) values (1) on conflict (id) do nothing;
alter table public.support_inbox_state enable row level security;
revoke all on public.support_inbox_state from anon, authenticated;
-- Logboek van de inbox-import (30 dagen): wat er met elke mail gebeurde (geen berichttekst)
create table if not exists public.support_inbox_log (
  id            bigserial primary key,
  at            timestamptz not null default now(),
  uid           bigint,
  message_id    text,
  sender        text,
  subject       text,
  result        text not null,
  ticket_number bigint,
  detail        text
);
create index if not exists support_inbox_log_at_idx on public.support_inbox_log (at desc);
alter table public.support_inbox_log enable row level security;
revoke all on public.support_inbox_log from anon, authenticated;
revoke all on sequence public.support_inbox_log_id_seq from anon, authenticated;
create or replace function public.bingr_support_inbox_lock(p_seconds int) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  insert into public.support_inbox_state (id) values (1) on conflict (id) do nothing;
  update public.support_inbox_state set lock_until = now() + make_interval(secs => greatest(10, least(p_seconds, 600)))
    where id = 1 and (lock_until is null or lock_until < now());
  return found;
end $$;
revoke all on function public.bingr_support_inbox_lock(int) from public, anon, authenticated;
grant execute on function public.bingr_support_inbox_lock(int) to service_role;

-- Aantallen per status voor het beheer (tab Support en de tegel "Open tickets"); unread = klant wacht op een reactie
-- die het beheer nog niet heeft gezien.
create or replace function public.bingr_support_counts() returns jsonb
language sql security definer set search_path = public as $$
  select jsonb_build_object(
    'new',      count(*) filter (where status = 'new'),
    'open',     count(*) filter (where status = 'open'),
    'pending',  count(*) filter (where status = 'pending'),
    'resolved', count(*) filter (where status = 'resolved'),
    'closed',   count(*) filter (where status = 'closed'),
    'active',   count(*) filter (where status in ('new', 'open', 'pending')),
    'unread',   count(*) filter (where status in ('new', 'open') and (admin_seen_at is null or last_customer_at > admin_seen_at)),
    'total',    count(*),
    'last_7d',  count(*) filter (where created_at > now() - interval '7 days'))
  from public.support_tickets;
$$;
-- Bingr-account bij een ticket (op user_id, anders op e-mailadres): alleen een samenvatting voor het beheer. Gevonden op
-- e-mailadres = linked false: dat account is NIET de eigenaar (security H1), het beheer toont het als "niet gekoppeld".
create or replace function public.bingr_support_account(p_user uuid, p_email text) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare u record; found_it boolean := false;
begin
  if p_user is not null then
    select id, email, created_at, last_sign_in_at, email_confirmed_at into u from auth.users where id = p_user;
    found_it := found;
  end if;
  if not found_it and coalesce(p_email, '') <> '' then
    select id, email, created_at, last_sign_in_at, email_confirmed_at into u from auth.users where lower(email) = lower(p_email) limit 1;
    found_it := found;
  end if;
  if not found_it then return null; end if;
  return jsonb_build_object(
    'id', u.id, 'email', u.email, 'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at,
    'confirmed', u.email_confirmed_at is not null, 'linked', p_user is not null and u.id = p_user,
    'device_count', (select count(*) from public.account_devices d where d.user_id = u.id),
    'platforms', (select coalesce(jsonb_agg(distinct d.platform), '[]'::jsonb) from public.account_devices d where d.user_id = u.id and d.platform <> ''),
    'app_versions', (select coalesce(jsonb_agg(distinct d.app_version), '[]'::jsonb) from public.account_devices d where d.user_id = u.id and d.app_version is not null),
    'last_seen_at', (select max(d.last_seen_at) from public.account_devices d where d.user_id = u.id),
    -- security H1: alleen gekoppelde tickets (user_id); een account op hetzelfde adres is geen bewijs van eigendom
    'tickets', (select count(*) from public.support_tickets t where t.user_id = u.id)
  );
end $$;
revoke all on function public.bingr_support_counts() from public, anon, authenticated;
revoke all on function public.bingr_support_account(uuid, text) from public, anon, authenticated;
grant execute on function public.bingr_support_counts() to service_role;
grant execute on function public.bingr_support_account(uuid, text) to service_role;

-- build 95: e-mailadressen van tickets altijd in kleine letters (de functie support schrijft ze zo), zodat de filters
-- email = '…' een gewone index gebruiken (support_tickets_email_idx op lower(email) blijft voor bingr_support_account).
update public.support_tickets set email = lower(email) where email <> lower(email);
do $$ begin
  alter table public.support_tickets add constraint support_tickets_email_lower_chk check (email = lower(email));
exception when duplicate_object then null; end $$;
create index if not exists support_tickets_email_created_idx on public.support_tickets (email, created_at);

-- build 95: inbox-import: oude ongelezen mails (eerste ronde of nieuwe UIDVALIDITY) in porties over meerdere rondes
-- (scan_until = hoogste UID van die achterstand, scan_cursor = laatst verwerkte UID daarin; null = geen achterstand), en
-- het inbox-logboek hooguit één keer per dag opruimen (last_cleanup_at).
alter table public.support_inbox_state add column if not exists scan_until bigint;
alter table public.support_inbox_state add column if not exists scan_cursor bigint;
alter table public.support_inbox_state add column if not exists last_cleanup_at timestamptz;
-- build 140: de import loopt niet meer met een cursor maar langs alle mails zonder het IMAP-trefwoord $BingrDone; het
-- logboek per map en UIDVALIDITY/UID is het vangnet voor servers zonder trefwoorden (scan_until/scan_cursor ongebruikt).
alter table public.support_inbox_log add column if not exists folder text;
alter table public.support_inbox_log add column if not exists uidvalidity bigint;
create index if not exists support_inbox_log_uid_idx on public.support_inbox_log (folder, uidvalidity, uid);

-- build 95: captcha zonder derde partij (proof-of-work, actie challenge van de functie support): elke salt mag maar één
-- keer een ticket maken. Alleen de functie (service role); dagelijks opgeruimd door bingr_support_cleanup.
create table if not exists public.support_pow_used (
  salt    text primary key,
  used_at timestamptz not null default now()
);
create index if not exists support_pow_used_at_idx on public.support_pow_used (used_at);
alter table public.support_pow_used enable row level security;
revoke all on public.support_pow_used from anon, authenticated;

-- build 95: AVG. Dagelijks (pg_cron-taak bingr-support-cleanup, klaargezet door de Backend-workflow):
--   gesloten tickets (met berichten, via on delete cascade) 24 maanden na de laatste activiteit weg;
--   ip_hash na 30 dagen leeg (alleen nodig voor de limieten van het afgelopen uur);
--   gebruikte captcha-salts na 1 dag weg; het logboek van pg_cron (cron.job_run_details) na 7 dagen weg.
create or replace function public.bingr_support_cleanup() returns jsonb
language plpgsql security definer set search_path = public as $$
declare t int := 0; i int := 0; p int := 0; c int := 0; s int := 0; b int := 0;
begin
  delete from public.support_tickets
  where status = 'closed' and greatest(last_reply_at, updated_at, coalesce(closed_at, updated_at)) < now() - interval '24 months';
  get diagnostics t = row_count;
  update public.support_tickets set ip_hash = null where ip_hash is not null and created_at < now() - interval '30 days';
  get diagnostics i = row_count;
  delete from public.support_pow_used where used_at < now() - interval '1 day';
  get diagnostics p = row_count;
  begin
    execute 'delete from cron.job_run_details where coalesce(end_time, start_time) < now() - interval ''7 days''';
    get diagnostics c = row_count;
  exception when others then
    raise notice 'cron.job_run_details niet opgeruimd: %', sqlerrm;
  end;
  -- build 134: registratiepogingen (IP-hashes) na 7 dagen weg
  if to_regprocedure('public.bingr_signup_attempts_cleanup()') is not null then s := public.bingr_signup_attempts_cleanup(); end if;
  -- bewaarplicht: aankopen zonder account 7 jaar na het einde van het boekjaar weg (bingr_billing_retention)
  if to_regprocedure('public.bingr_billing_retention(timestamptz)') is not null then b := public.bingr_billing_retention(); end if;
  return jsonb_build_object('tickets', t, 'ip_hash', i, 'pow', p, 'cron_runs', c, 'signup_attempts', s, 'purchases', b);
end $$;
revoke all on function public.bingr_support_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_support_cleanup() to service_role;

-- build 95: account verwijderd -> ook de supporttickets (met berichten) van dat account. Security H1: alleen tickets die
-- echt bij het account horen (user_id: ingelogd aangemaakt of met de geheime link gekoppeld), nooit op e-mailadres;
-- gast-tickets met hetzelfde adres blijven staan. Aan te roepen door het beheer vóór het verwijderen van de gebruiker; de
-- trigger hieronder doet het ook vanzelf bij elk verwijderen uit auth.users (device-auth delete_account en het beheer).
create or replace function public.bingr_support_delete_user(uid uuid) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if uid is null then return 0; end if;
  delete from public.support_tickets t where t.user_id = uid;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.bingr_support_delete_user(uuid) from public, anon, authenticated;
grant execute on function public.bingr_support_delete_user(uuid) to service_role;
create or replace function public.bingr_support_user_deleted() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  begin
    perform public.bingr_support_delete_user(old.id);
  exception when others then
    -- het verwijderen van het account mag hier nooit op vastlopen
    raise warning 'supporttickets van % niet verwijderd: %', old.id, sqlerrm;
  end;
  return old;
end $$;
revoke all on function public.bingr_support_user_deleted() from public, anon, authenticated;
drop trigger if exists bingr_support_user_deleted on auth.users;
create trigger bingr_support_user_deleted before delete on auth.users
  for each row execute function public.bingr_support_user_deleted();

-- Statusmonitors voor support: de functie (meteen actief) en de site (staat uit tot support.bingr.online online is;
-- aanzetten in het beheer, tab Status).
insert into public.status_monitors (id, name_nl, name_en, grp, kind, target, keyword, interval_min, public, enabled, builtin, sort) values
  ('support',   'Supporttickets',               'Support tickets',              'server',  'fn',          'support',                                null,         5,  true,  true,  true, 45),
  ('site-sup',  'Supportsite',                  'Support site',                 'website', 'http',        'https://support.bingr.online/',          'content="support"', 5, true, false, true, 55)
on conflict (id) do nothing;
-- support.bingr.online staat online: de monitor Supportsite één keer aanzetten (daarna beslist het beheer)
do $$ begin
  if not exists (select 1 from public.bingr_migrations where name = 'support_site_monitor_on') then
    update public.status_monitors set enabled = true where id = 'site-sup';
    insert into public.bingr_migrations (name) values ('support_site_monitor_on');
  end if;
end $$;
-- Build 82: statuspagina, kortere namen voor de apps en Opslag (profielfoto's) niet meer openbaar (wel gecontroleerd, in het
-- beheer zichtbaar). Eén keer; daarna beslist het beheer (tab Status).
do $$ begin
  if not exists (select 1 from public.bingr_migrations where name = 'status_names_build82') then
    update public.status_monitors set name_nl = 'Android', name_en = 'Android' where id = 'apk';
    update public.status_monitors set name_nl = 'Samsung TV', name_en = 'Samsung TV' where id = 'wgt';
    update public.status_monitors set name_nl = 'Apple (iOS, iPadOS, tvOS, macOS)', name_en = 'Apple (iOS, iPadOS, tvOS, macOS)' where id = 'apple';
    update public.status_monitors set public = false where id = 'storage';
    insert into public.bingr_migrations (name) values ('status_names_build82');
  end if;
end $$;

-- ============================================================================================================
-- Statuspagina 2.0: meldingen (storingen en gepland onderhoud) met tijdlijn, getroffen onderdelen en abonnees.
-- Alleen de Edge Function `status` (service role) leest en schrijft hierin; het beheer gaat via de functie admin.
--   status_notices            één storing of onderhoud. kind: incident | maintenance.
--                             incident:    status investigating | identified | monitoring | resolved, impact none | minor | major | critical
--                             maintenance: status scheduled | in_progress | completed | cancelled (begin/einde volgen window_start/-end)
--                             auto = aangemaakt door een monitor; auto_resolve = sluit vanzelf als alle gekoppelde storingen voorbij zijn;
--                             edited = in het beheer aangepast (titel blijft dan staan)
--   status_notice_components  getroffen onderdelen (monitor-id) met impact degraded | partial | major | maintenance
--   status_notice_updates     tijdlijn: status + bericht (nl/en) + tijd
--   status_subscribers        e-mailabonnees (dubbele opt-in; één token voor bevestigen en afmelden)
--   status_mail_queue         te versturen meldingen (in porties, per run van de planning)
create table if not exists public.status_notices (
  id            bigserial primary key,
  kind          text not null default 'incident',
  title_nl      text not null,
  title_en      text not null default '',
  impact        text not null default 'minor',
  status        text not null default 'investigating',
  started_at    timestamptz not null default now(),
  resolved_at   timestamptz,
  window_start  timestamptz,
  window_end    timestamptz,
  auto          boolean not null default false,
  auto_resolve  boolean not null default false,
  edited        boolean not null default false,
  notify        boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
do $$ begin
  alter table public.status_notices add constraint status_notices_kind_chk check (kind in ('incident', 'maintenance'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.status_notices add constraint status_notices_impact_chk check (impact in ('none', 'minor', 'major', 'critical', 'maintenance'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.status_notices add constraint status_notices_status_chk check (status in
    ('investigating', 'identified', 'monitoring', 'resolved', 'scheduled', 'in_progress', 'completed', 'cancelled'));
exception when duplicate_object then null; end $$;
create index if not exists status_notices_started_idx on public.status_notices (started_at desc);
create index if not exists status_notices_open_idx on public.status_notices (kind, status) where resolved_at is null;
alter table public.status_notices enable row level security;
revoke all on public.status_notices from anon, authenticated;

create table if not exists public.status_notice_components (
  notice_id   bigint not null references public.status_notices(id) on delete cascade,
  monitor_id  text not null references public.status_monitors(id) on delete cascade,
  impact      text not null default 'major',
  primary key (notice_id, monitor_id)
);
do $$ begin
  alter table public.status_notice_components add constraint status_notice_components_impact_chk check (impact in ('degraded', 'partial', 'major', 'maintenance'));
exception when duplicate_object then null; end $$;
create index if not exists status_notice_components_monitor_idx on public.status_notice_components (monitor_id);
alter table public.status_notice_components enable row level security;
revoke all on public.status_notice_components from anon, authenticated;

create table if not exists public.status_notice_updates (
  id         bigserial primary key,
  notice_id  bigint not null references public.status_notices(id) on delete cascade,
  status     text not null,
  body_nl    text not null default '',
  body_en    text not null default '',
  auto       boolean not null default false,
  at         timestamptz not null default now()
);
create index if not exists status_notice_updates_notice_idx on public.status_notice_updates (notice_id, at desc);
alter table public.status_notice_updates enable row level security;
revoke all on public.status_notice_updates from anon, authenticated;

-- automatische storingen per monitor hangen aan een melding
alter table public.status_incidents add column if not exists notice_id bigint references public.status_notices(id) on delete set null;
create index if not exists status_incidents_notice_idx on public.status_incidents (notice_id) where notice_id is not null;

create table if not exists public.status_subscribers (
  id               bigserial primary key,
  email            text not null,
  lang             text not null default 'nl',
  token            text not null,
  confirmed_at     timestamptz,
  confirm_sent_at  timestamptz,
  last_sent_at     timestamptz,
  created_at       timestamptz not null default now()
);
create unique index if not exists status_subscribers_email_idx on public.status_subscribers (lower(email));
create unique index if not exists status_subscribers_token_idx on public.status_subscribers (token);
do $$ begin
  alter table public.status_subscribers add constraint status_subscribers_lang_chk check (lang in ('nl', 'en'));
exception when duplicate_object then null; end $$;
alter table public.status_subscribers enable row level security;
revoke all on public.status_subscribers from anon, authenticated;

create table if not exists public.status_mail_queue (
  id          bigserial primary key,
  notice_id   bigint not null references public.status_notices(id) on delete cascade,
  update_id   bigint references public.status_notice_updates(id) on delete cascade,
  created_at  timestamptz not null default now(),
  send_after  timestamptz not null default now(),
  cursor      bigint not null default 0,   -- laatst gemailde abonnee (id)
  sent        int not null default 0,
  failed      int not null default 0,
  cancelled   boolean not null default false,
  done_at     timestamptz
);
create index if not exists status_mail_queue_todo_idx on public.status_mail_queue (send_after) where done_at is null;
alter table public.status_mail_queue enable row level security;
revoke all on public.status_mail_queue from anon, authenticated;

-- één mailronde tegelijk (planning en beheer)
alter table public.status_runner add column if not exists mail_until timestamptz not null default 'epoch';
create or replace function public.bingr_status_mail_lock() returns boolean
language plpgsql security definer set search_path = public as $$
declare got int;
begin
  update public.status_runner set mail_until = now() + interval '75 seconds' where id = 1 and mail_until < now();
  get diagnostics got = row_count;
  return got > 0;
end $$;
create or replace function public.bingr_status_mail_unlock() returns void
language sql security definer set search_path = public as $$
  update public.status_runner set mail_until = 'epoch' where id = 1;
$$;

-- tellers voor het beheer
create or replace function public.bingr_status_subscriber_counts() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'confirmed', count(*) filter (where confirmed_at is not null),
    'pending',   count(*) filter (where confirmed_at is null),
    'nl',        count(*) filter (where confirmed_at is not null and lang = 'nl'),
    'en',        count(*) filter (where confirmed_at is not null and lang = 'en'),
    'last_7d',   count(*) filter (where confirmed_at > now() - interval '7 days'),
    'queue',     (select count(*) from public.status_mail_queue where done_at is null and not cancelled))
  from public.status_subscribers;
$$;

-- opruimen: onbevestigde aanmeldingen na 7 dagen, verwerkte mailrondes na 60 dagen
create or replace function public.bingr_status_cleanup2() returns void
language sql security definer set search_path = public as $$
  delete from public.status_subscribers where confirmed_at is null and created_at < now() - interval '7 days';
  delete from public.status_mail_queue where done_at is not null and done_at < now() - interval '60 days';
$$;
revoke all on function public.bingr_status_mail_lock() from public, anon, authenticated;
revoke all on function public.bingr_status_mail_unlock() from public, anon, authenticated;
revoke all on function public.bingr_status_subscriber_counts() from public, anon, authenticated;
revoke all on function public.bingr_status_cleanup2() from public, anon, authenticated;
grant execute on function public.bingr_status_mail_lock() to service_role;
grant execute on function public.bingr_status_mail_unlock() to service_role;
grant execute on function public.bingr_status_subscriber_counts() to service_role;
grant execute on function public.bingr_status_cleanup2() to service_role;

-- eenmalig: bestaande storingen van openbare monitors (laatste 90 dagen) als afgesloten melding, zodat de pagina
-- en de geschiedenis niet leeg beginnen
do $$
declare r record; nid bigint;
begin
  if exists (select 1 from public.bingr_migrations where name = 'status_notices_backfill') then return; end if;
  for r in select i.id, i.monitor_id, i.started_at, i.ended_at, m.name_nl, m.name_en
           from public.status_incidents i join public.status_monitors m on m.id = i.monitor_id
           where i.notice_id is null and i.ended_at is not null and i.started_at > now() - interval '90 days'
             and m.public and m.kind <> 'devices'
           order by i.started_at loop
    insert into public.status_notices (kind, title_nl, title_en, impact, status, started_at, resolved_at, auto, auto_resolve, notify, created_at, updated_at)
    values ('incident', 'Storing bij ' || r.name_nl, 'Outage affecting ' || r.name_en, 'major', 'resolved', r.started_at, r.ended_at, true, true, false, r.started_at, r.ended_at)
    returning id into nid;
    insert into public.status_notice_components (notice_id, monitor_id, impact) values (nid, r.monitor_id, 'major');
    insert into public.status_notice_updates (notice_id, status, body_nl, body_en, auto, at) values
      (nid, 'investigating', 'Onze monitoring zag dat ' || r.name_nl || ' niet bereikbaar was. We zochten het uit.',
            'Our monitoring detected that ' || r.name_en || ' was unavailable. We looked into it.', true, r.started_at),
      (nid, 'resolved', r.name_nl || ' werkt weer normaal.', r.name_en || ' is working normally again.', true, r.ended_at);
    update public.status_incidents set notice_id = nid where id = r.id;
  end loop;
  insert into public.bingr_migrations (name) values ('status_notices_backfill');
end $$;

-- ============================================================================================================
-- Abonnementen: Gratis en Lifetime (€ 4,99 eenmalig). Contract in docs/ACCOUNT.md ("Abonnementen").
-- Eén rij per account met een abonnement of eigen limieten; geen rij = gratis. Standaardlimieten staan in
-- supabase/functions/_shared/plans.ts (gratis: 1 stream, 2 apparaten (build 157, was 8), 1 server; lifetime: 3, 15, onbeperkt);
-- max_streams / max_devices = eigen limiet uit het beheer (null = standaard van het abonnement).
-- source: 'legacy' (bestaand account, cadeau bij de invoering), 'admin' (beheer) of 'purchase' (betaald).
-- De gebruiker leest alleen zijn eigen rij; schrijven doen alleen device-auth en admin (service role).
create table if not exists public.account_plans (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  plan        text not null default 'free' check (plan in ('free', 'lifetime')),
  max_streams int check (max_streams is null or max_streams between 1 and 50),
  max_devices int check (max_devices is null or max_devices between 1 and 200),
  source      text check (source is null or source in ('legacy', 'admin', 'purchase')),
  note        text check (note is null or char_length(note) <= 500),
  granted_by  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.account_plans enable row level security;
revoke all on public.account_plans from anon, authenticated;
grant select on public.account_plans to authenticated;
drop policy if exists "eigen abonnement lezen" on public.account_plans;
create policy "eigen abonnement lezen" on public.account_plans for select to authenticated using (user_id = auth.uid());
create index if not exists account_plans_plan_idx on public.account_plans (plan);

-- Instellingen van de apps (sleutel -> jsonb), alleen voor de functies (service role). upgrade_link: per platform of de
-- apps een link/knop naar bingr.online/upgrade/ tonen (apple = ios, ipados, tvos, macos). Bestaande waarden blijven staan.
create table if not exists public.app_settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.app_settings enable row level security;
revoke all on public.app_settings from anon, authenticated;
insert into public.app_settings (key, value) values
  ('upgrade_link', '{"apple": false, "android": true, "androidtv": true, "tizen": true, "web": true}'::jsonb)
on conflict (key) do nothing;

-- Eenmalig: alle accounts die bij de invoering al bestaan krijgen Lifetime cadeau (source 'legacy'). De markering
-- plans_legacy_done in app_settings zorgt dat een latere deploy nieuwe accounts (gratis) nooit Lifetime geeft.
do $$
declare n int;
begin
  if exists (select 1 from public.app_settings where key = 'plans_legacy_done') then return; end if;
  insert into public.account_plans (user_id, plan, source, note, granted_by)
  select u.id, 'lifetime', 'legacy', 'Bestaand account bij de invoering van abonnementen', 'systeem'
  from auth.users u where not exists (select 1 from public.account_plans p where p.user_id = u.id);
  get diagnostics n = row_count;
  insert into public.app_settings (key, value) values ('plans_legacy_done', jsonb_build_object('at', now(), 'accounts', n));
  raise notice 'Abonnementen: % bestaande accounts kregen Lifetime (legacy)', n;
end $$;

-- ============================================================================================================
-- build 133: betalen via Stripe (functies billing en stripe-webhook, docs/ACCOUNT.md "Betalen (Stripe, build 133)").
-- billing_purchases: één rij per Checkout Session van Lifetime. status: pending (afgerond, betaling nog onderweg), paid,
-- failed, refunded (volledig terugbetaald), disputed (chargeback). Geen e-mailadressen, namen of betaalgegevens: alleen het
-- account, de Stripe-id's, het bedrag en de status. De gebruiker leest alleen zijn eigen rijen; schrijven alleen de functies.
-- Account verwijderd: de aankoop blijft (fiscale bewaarplicht) met user_id null en user_deleted_at; zie "Bewaarplicht" hieronder.
-- >>> unittest billing
create table if not exists public.billing_purchases (
  id                bigint generated always as identity primary key,
  user_id           uuid references auth.users(id) on delete set null,
  stripe_session_id text not null unique check (stripe_session_id ~ '^cs_[A-Za-z0-9_]+$' and char_length(stripe_session_id) <= 255),
  payment_intent    text check (payment_intent is null or (payment_intent ~ '^pi_[A-Za-z0-9_]+$' and char_length(payment_intent) <= 255)),
  amount            int not null check (amount >= 0),
  currency          text not null default 'eur' check (currency ~ '^[a-z]{3}$'),
  status            text not null check (status in ('pending', 'paid', 'failed', 'refunded', 'disputed')),
  paid_at           timestamptz,
  refunded_at       timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create index if not exists billing_purchases_user_idx on public.billing_purchases (user_id, created_at desc);
create index if not exists billing_purchases_pi_idx on public.billing_purchases (payment_intent) where payment_intent is not null;
create index if not exists billing_purchases_paid_idx on public.billing_purchases (paid_at) where paid_at is not null;
alter table public.billing_purchases enable row level security;
revoke all on public.billing_purchases from anon, authenticated;
grant select on public.billing_purchases to authenticated;
drop policy if exists "eigen aankopen lezen" on public.billing_purchases;
create policy "eigen aankopen lezen" on public.billing_purchases for select to authenticated using (user_id = auth.uid());
-- Verwerkte Stripe-events (idempotentie van de webhook). Alleen id, type en resultaat; na 90 dagen weg (bingr_billing_cleanup).
create table if not exists public.billing_events (
  id         text primary key check (id ~ '^evt_[A-Za-z0-9_]+$'),
  type       text not null,
  result     text,
  created_at timestamptz not null default now()
);
alter table public.billing_events enable row level security;
revoke all on public.billing_events from anon, authenticated;
-- build 167: ook de verwerkte notificaties van Apple (billing_apple_events, hieronder); plpgsql zodat de tabel er bij het
-- aanmaken van de functie nog niet hoeft te zijn
create or replace function public.bingr_billing_cleanup() returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.billing_events where created_at < now() - interval '90 days';
  if to_regclass('public.billing_apple_events') is not null then
    delete from public.billing_apple_events where created_at < now() - interval '90 days';
  end if;
end $$;
revoke all on function public.bingr_billing_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_billing_cleanup() to service_role;
-- Beheer: aankopen in de gebruikerslijst en het overzicht (laatste aankoop per account: datum, bedrag, status)
create or replace function public.bingr_admin_purchase(p_user uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('purchased_at', coalesce(b.paid_at, b.created_at), 'amount', b.amount, 'currency', b.currency, 'status', b.status,
                            'refunded_at', b.refunded_at)
    from public.billing_purchases b where b.user_id = p_user and b.status in ('paid', 'refunded', 'disputed')
   order by coalesce(b.paid_at, b.created_at) desc limit 1
$$;
revoke all on function public.bingr_admin_purchase(uuid) from public, anon, authenticated;
grant execute on function public.bingr_admin_purchase(uuid) to service_role;

-- Beheer, tab Omzet (functie admin, actie revenue; bingr-beheer). Per aankoop ook de Stripe-kosten en het netto bedrag
-- (balance transaction), de btw volgens Stripe Tax (alleen met automatic_tax, anders null), het type betaalmethode en het
-- land (alleen landcode). De webhook vult dit bij betaling, bij charge.updated of via admin revenue_backfill. Geen
-- persoonsgegevens: geen kaartnummers, namen of adressen.
alter table public.billing_purchases
  add column if not exists charge_id      text check (charge_id is null or (charge_id ~ '^(ch|py)_[A-Za-z0-9_]+$' and char_length(charge_id) <= 255)),
  add column if not exists fee            int check (fee is null or fee >= 0),
  add column if not exists net_amount     int,
  add column if not exists tax_amount     int check (tax_amount is null or tax_amount >= 0),
  add column if not exists payment_method text check (payment_method is null or payment_method ~ '^[a-z_]{1,32}$'),
  add column if not exists country        text check (country is null or country ~ '^[A-Z]{2}$'),
  add column if not exists details_at     timestamptz;
-- Terugbetalingen (ook gedeeltelijk) en chargebacks: één rij per Stripe-id (re_…, dp_…; zonder Stripe-sleutel één rij per
-- charge ch_… met het totaal). Alleen bedrag, kosten (dispute fee) en moment. Alleen de functies (service role).
create table if not exists public.billing_refunds (
  id          text primary key check (id ~ '^(re|pyr|dp|du|ch|py)_[A-Za-z0-9_]+$' and char_length(id) <= 255),
  purchase_id bigint not null references public.billing_purchases(id) on delete cascade,
  kind        text not null check (kind in ('refund', 'dispute')),
  amount      int not null check (amount >= 0),
  fee         int not null default 0 check (fee >= 0),
  refunded_at timestamptz not null,
  created_at  timestamptz not null default now()
);
create index if not exists billing_refunds_purchase_idx on public.billing_refunds (purchase_id);
create index if not exists billing_refunds_at_idx on public.billing_refunds (refunded_at);
create index if not exists billing_purchases_nofee_idx on public.billing_purchases (paid_at) where fee is null and payment_intent is not null;
alter table public.billing_refunds enable row level security;
revoke all on public.billing_refunds from anon, authenticated;
-- terugbetalingen van vóór deze tabel: één rij per aankoop (volledig bedrag, op refunded_at)
insert into public.billing_refunds (id, purchase_id, kind, amount, refunded_at)
select 'ch_legacy_' || b.id, b.id, case when b.status = 'disputed' then 'dispute' else 'refund' end, b.amount, coalesce(b.refunded_at, b.updated_at)
  from public.billing_purchases b
 where b.status in ('refunded', 'disputed') and not exists (select 1 from public.billing_refunds r where r.purchase_id = b.id)
on conflict (id) do nothing;

-- Bewaarplicht (fiscaal, 7 jaar): aankopen en terugbetalingen blijven staan als het account wordt verwijderd (device-auth
-- delete_account, het beheer of het opruimen), maar zonder koppeling aan het account: user_id wordt null (on delete set
-- null) en user_deleted_at het moment van verwijderen (trigger hieronder). Er staan in deze tabellen geen e-mailadressen,
-- namen of adressen; de kwitantie-URL wordt niet bewaard (die haalt de functie billing live bij Stripe, alleen voor het
-- eigen account). Wat blijft: datum, bedrag, btw, Stripe-kosten, betaalmethode (soort), land (code), status en de
-- Stripe-id's (de boekhouding gaat uit van Stripe). RLS: user_id = auth.uid(), dus een rij zonder account ziet niemand.
-- Na 7 jaar na het einde van het boekjaar weg (bingr_billing_retention, dagelijks via bingr_support_cleanup).
-- Migratie (herhaalbaar): user_id mag leeg, de foreign key van on delete cascade naar on delete set null.
alter table public.billing_purchases add column if not exists user_deleted_at timestamptz;
alter table public.billing_purchases alter column user_id drop not null;
do $$
declare c record;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.billing_purchases'::regclass and contype = 'f' and confrelid = 'auth.users'::regclass
              and confdeltype <> 'n' loop
    execute format('alter table public.billing_purchases drop constraint %I', c.conname);
  end loop;
  if not exists (select 1 from pg_constraint where conrelid = 'public.billing_purchases'::regclass and contype = 'f'
                    and confrelid = 'auth.users'::regclass and confdeltype = 'n') then
    alter table public.billing_purchases add constraint billing_purchases_user_id_fkey
      foreign key (user_id) references auth.users(id) on delete set null;
  end if;
end $$;
create index if not exists billing_purchases_unlinked_idx on public.billing_purchases (user_deleted_at) where user_id is null;
-- user_id van gevuld naar leeg (de foreign key bij het verwijderen van het account): moment vastleggen. Werkt voor elke
-- manier van verwijderen, want on delete set null is een update op deze tabel.
create or replace function public.bingr_billing_user_unlinked() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.user_id is not null and new.user_id is null then
    new.user_deleted_at := coalesce(new.user_deleted_at, now());
    new.updated_at := now();
  end if;
  return new;
end $$;
revoke all on function public.bingr_billing_user_unlinked() from public, anon, authenticated;
drop trigger if exists bingr_billing_user_unlinked on public.billing_purchases;
create trigger bingr_billing_user_unlinked before update of user_id on public.billing_purchases
  for each row execute function public.bingr_billing_user_unlinked();
-- Bewaartermijn: 7 jaar na het einde van het boekjaar (kalenderjaar, Europe/Amsterdam) van het laatste moment van de
-- aankoop (aangemaakt, betaald, terugbetaald of een terugbetaling/chargeback in billing_refunds). Een aankoop uit 2026 mag
-- dus vanaf 1 januari 2034 weg. Alleen aankopen zonder account (bij een bestaand account blijven ze tot het account wordt
-- verwijderd); de terugbetalingen gaan mee (on delete cascade). Terug: aantal verwijderde aankopen.
create or replace function public.bingr_billing_retention(p_now timestamptz default now()) returns int
language plpgsql security definer set search_path = public as $$
declare cutoff timestamptz; n int;
begin
  cutoff := (date_trunc('year', p_now at time zone 'Europe/Amsterdam') - interval '7 years') at time zone 'Europe/Amsterdam';
  delete from public.billing_purchases b
   where b.user_id is null
     and greatest(b.created_at, b.paid_at, b.refunded_at) < cutoff
     and not exists (select 1 from public.billing_refunds r where r.purchase_id = b.id and r.refunded_at >= cutoff);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.bingr_billing_retention(timestamptz) from public, anon, authenticated;
grant execute on function public.bingr_billing_retention(timestamptz) to service_role;
-- btw-tarief voor de omzet zonder Stripe Tax (bedragen zijn incl. btw): btw = bruto × tarief / (100 + tarief). In te stellen
-- in het beheer (tab Omzet, actie revenue_vat_set); een bestaande waarde blijft staan.
insert into public.app_settings (key, value) values ('revenue_vat', '{"rate": 21}'::jsonb) on conflict (key) do nothing;

-- Btw-tarief (0–50, standaard 21) en het filter op modus (live = cs_live_…, test = cs_test_…, all) als SQL-stukken voor
-- de omzetfuncties hieronder (build 167: Apple op environment). Intern (geen execute voor de API-rollen).
create or replace function public.bingr_revenue_rate() returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select case when (value->>'rate') ~ '^\d{1,2}(\.\d{1,2})?$' and (value->>'rate')::numeric <= 50
                               then (value->>'rate')::numeric end from public.app_settings where key = 'revenue_vat'), 21)
$$;
revoke all on function public.bingr_revenue_rate() from public, anon, authenticated, service_role;
-- Omzet Apple (App Store Connect): web_live / web_test / web_all = alleen de website (Stripe); de Apple-cijfers komen dan
-- uit apple_sales_daily (bingr_admin_revenue_apple, onderaan dit bestand).
create or replace function public.bingr_revenue_filter(p_mode text) returns text
language sql immutable set search_path = '' as $$
  select case p_mode
    when 'live' then ' and (b.stripe_session_id like ''cs\_live\_%'' or (b.provider = ''apple'' and b.environment = ''live''))'
    when 'test' then ' and (b.stripe_session_id like ''cs\_test\_%'' or (b.provider = ''apple'' and b.environment = ''test''))'
    when 'web_live' then ' and b.provider = ''stripe'' and b.stripe_session_id like ''cs\_live\_%'''
    when 'web_test' then ' and b.provider = ''stripe'' and b.stripe_session_id like ''cs\_test\_%'''
    when 'web_all' then ' and b.provider = ''stripe'''
    else '' end
$$;
revoke all on function public.bingr_revenue_filter(text) from public, anon, authenticated, service_role;

-- Totalen van één tijdvak: aankopen op paid_at (ook als ze later zijn terugbetaald), terugbetalingen/chargebacks op hun
-- eigen moment. Btw per aankoop: Stripe Tax (tax_amount) als bekend, anders bruto × tarief / (100 + tarief); van een
-- terugbetaling het evenredige deel. Alleen aantallen en bedragen (centen, eur), plus verdeling per betaalmethode en land.
create or replace function public.bingr_revenue_sum(p_from timestamptz, p_to timestamptz, p_mode text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare res jsonb; rate numeric := public.bingr_revenue_rate(); f text := public.bingr_revenue_filter(p_mode); vat text;
begin
  vat := format('coalesce(b.tax_amount, round(b.amount * %s / (100 + %s)))', rate, rate);
  execute format($q$
    with p as (select b.amount, b.fee, b.tax_amount, b.payment_method, b.country, b.provider, (%2$s)::bigint vat from public.billing_purchases b
                where b.status in ('paid', 'refunded', 'disputed') and b.currency = 'eur' and b.paid_at >= $1 and b.paid_at < $2 %1$s),
         r as (select r.amount, r.fee, r.kind, round(r.amount::numeric * (%2$s) / nullif(b.amount, 0))::bigint vat
                 from public.billing_refunds r join public.billing_purchases b on b.id = r.purchase_id
                where b.currency = 'eur' and r.refunded_at >= $1 and r.refunded_at < $2 %1$s)
    select jsonb_build_object(
      'count', (select count(*) from p), 'gross', (select coalesce(sum(amount), 0) from p), 'vat', (select coalesce(sum(vat), 0) from p),
      'fees', (select coalesce(sum(fee), 0) from p) + (select coalesce(sum(fee), 0) from r),
      'refunds', (select coalesce(sum(amount), 0) from r), 'refunds_vat', (select coalesce(sum(vat), 0) from r),
      'refund_count', (select count(*) from r where kind = 'refund'), 'dispute_count', (select count(*) from r where kind = 'dispute'),
      'missing_fees', (select count(*) from p where fee is null), 'with_tax', (select count(*) from p where tax_amount is not null),
      'by_method', (select coalesce(jsonb_agg(jsonb_build_object('key', k, 'count', c, 'gross', g) order by g desc, k), '[]'::jsonb)
                      from (select coalesce(payment_method, '?') k, count(*) c, sum(amount) g from p group by 1) x),
      'by_country', (select coalesce(jsonb_agg(jsonb_build_object('key', k, 'count', c, 'gross', g) order by g desc, k), '[]'::jsonb)
                       from (select coalesce(country, '?') k, count(*) c, sum(amount) g from p group by 1) x),
      -- build 167: per betaalroute (stripe / apple)
      'by_provider', (select coalesce(jsonb_agg(jsonb_build_object('key', k, 'count', c, 'gross', g) order by g desc, k), '[]'::jsonb)
                        from (select coalesce(provider, 'stripe') k, count(*) c, sum(amount) g from p group by 1) x))
  $q$, f, vat) into res using p_from, p_to;
  return res;
end $$;
revoke all on function public.bingr_revenue_sum(timestamptz, timestamptz, text) from public, anon, authenticated, service_role;

-- p_edges: grenzen van de tijdvakken (zoals bingr_admin_insights); p_mode: live | test | all; p_ranges: [{key, from, to}]
-- (max. 8) voor de tegels (deze maand, vorige maand, dit jaar, totaal) en de gekozen periode. Antwoord: {rate, live_count,
-- test_count, series: {count, gross, vat, fees, refunds, refunds_vat, refund_count: [per tijdvak]}, ranges: {key: totalen}}.
create or replace function public.bingr_admin_revenue(p_edges timestamptz[], p_mode text default 'all', p_ranges jsonb default '[]'::jsonb)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare n int := coalesce(array_length(p_edges, 1), 0) - 1; rate numeric := public.bingr_revenue_rate(); f text; vat text;
        paid text; refs text; rg jsonb; ranges jsonb := '{}'::jsonb;
begin
  if n < 1 or n > 1000 or array_position(p_edges, null) is not null then return null; end if;
  if exists (select 1 from generate_series(1, n) i where p_edges[i] >= p_edges[i + 1]) then return null; end if;
  if p_mode is null or p_mode not in ('live', 'test', 'all', 'web_live', 'web_test', 'web_all') then return null; end if;
  if jsonb_typeof(p_ranges) <> 'array' or jsonb_array_length(p_ranges) > 8 then return null; end if;
  f := public.bingr_revenue_filter(p_mode);
  vat := format('coalesce(b.tax_amount, round(b.amount * %s / (100 + %s)))', rate, rate);
  paid := 'from public.billing_purchases b where b.status in (''paid'', ''refunded'', ''disputed'') and b.currency = ''eur''
            and b.paid_at >= $2 and b.paid_at < $3' || f;
  refs := 'from public.billing_refunds r join public.billing_purchases b on b.id = r.purchase_id where b.currency = ''eur''
            and r.refunded_at >= $2 and r.refunded_at < $3' || f;
  for rg in select * from jsonb_array_elements(p_ranges) loop
    if coalesce(rg->>'key', '') !~ '^[a-z_]{1,20}$' or (rg->>'from') is null or (rg->>'to') is null then return null; end if;
    ranges := ranges || jsonb_build_object(rg->>'key', public.bingr_revenue_sum((rg->>'from')::timestamptz, (rg->>'to')::timestamptz, p_mode));
  end loop;
  return jsonb_build_object(
    'rate', rate,
    'live_count', (select count(*) from public.billing_purchases b where b.status in ('paid', 'refunded', 'disputed')
                     and (b.stripe_session_id like 'cs\_live\_%' or (b.provider = 'apple' and b.environment = 'live'))),
    'test_count', (select count(*) from public.billing_purchases b where b.status in ('paid', 'refunded', 'disputed')
                     and (b.stripe_session_id like 'cs\_test\_%' or (b.provider = 'apple' and b.environment = 'test'))),
    'series', jsonb_build_object(
      'count', public.bingr_insights_bin(p_edges, 'select b.paid_at, 1 ' || paid),
      'gross', public.bingr_insights_bin(p_edges, 'select b.paid_at, b.amount ' || paid),
      'vat', public.bingr_insights_bin(p_edges, format('select b.paid_at, %s ', vat) || paid),
      'fees', public.bingr_insights_bin(p_edges, 'select b.paid_at, coalesce(b.fee, 0) ' || paid || ' union all select r.refunded_at, r.fee ' || refs),
      'refunds', public.bingr_insights_bin(p_edges, 'select r.refunded_at, r.amount ' || refs),
      'refunds_vat', public.bingr_insights_bin(p_edges, format('select r.refunded_at, round(r.amount::numeric * (%s) / nullif(b.amount, 0)) ', vat) || refs),
      'refund_count', public.bingr_insights_bin(p_edges, 'select r.refunded_at, 1 ' || refs)),
    'ranges', ranges);
end $$;
revoke all on function public.bingr_admin_revenue(timestamptz[], text, jsonb) from public, anon, authenticated;
grant execute on function public.bingr_admin_revenue(timestamptz[], text, jsonb) to service_role;

-- CSV-export van de tab Omzet: per aankoop (paid_at in de periode) en per terugbetaling/chargeback (op dat moment) alleen
-- datum, soort, bedrag, btw, kosten, methode en land; geen account, e-mail, naam of Stripe-id. Max. 5000 rijen.
create or replace function public.bingr_admin_revenue_rows(p_from timestamptz, p_to timestamptz, p_mode text default 'all') returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare res jsonb; rate numeric := public.bingr_revenue_rate(); f text; vat text;
begin
  if p_from is null or p_to is null or p_from >= p_to or p_mode is null or p_mode not in ('live', 'test', 'all', 'web_live', 'web_test', 'web_all') then return null; end if;
  f := public.bingr_revenue_filter(p_mode);
  vat := format('coalesce(b.tax_amount, round(b.amount * %s / (100 + %s)))', rate, rate);
  execute format($q$
    select coalesce(jsonb_agg(x.j order by x.at), '[]'::jsonb) from (
      select u.at, u.j from (
        select b.paid_at at, jsonb_build_object('at', b.paid_at, 'kind', 'purchase', 'amount', b.amount, 'vat', (%2$s)::bigint, 'fee', b.fee,
                 'method', b.payment_method, 'country', b.country, 'tax', b.tax_amount is not null) j
          from public.billing_purchases b
         where b.status in ('paid', 'refunded', 'disputed') and b.currency = 'eur' and b.paid_at >= $1 and b.paid_at < $2 %1$s
        union all
        select r.refunded_at, jsonb_build_object('at', r.refunded_at, 'kind', r.kind, 'amount', -r.amount,
                 'vat', -round(r.amount::numeric * (%2$s) / nullif(b.amount, 0))::bigint, 'fee', r.fee,
                 'method', b.payment_method, 'country', b.country, 'tax', b.tax_amount is not null)
          from public.billing_refunds r join public.billing_purchases b on b.id = r.purchase_id
         where b.currency = 'eur' and r.refunded_at >= $1 and r.refunded_at < $2 %1$s) u
      order by u.at limit 5000) x
  $q$, f, vat) into res using p_from, p_to;
  return res;
end $$;
revoke all on function public.bingr_admin_revenue_rows(timestamptz, timestamptz, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_revenue_rows(timestamptz, timestamptz, text) to service_role;

-- ---- build 167: Apple-aankopen en gastaankopen (docs/ACCOUNT.md, "Build 167: alleen Lifetime") ----
-- provider: 'stripe' (standaard) of 'apple'. Apple: apple_original_transaction_id (uniek; wie het eerst claimt, krijgt hem),
-- apple_transaction_id, environment live|test (Production / Sandbox). stripe_session_id is dan leeg.
-- Gastaankoop (Stripe zonder account, aanvulling 1): user_id null, claim_token_hash (SHA-256 van het claimtoken, 30 dagen,
-- claim_expires_at), claim_email_hash (SHA-256 van het kleine-letter-e-mailadres uit Stripe; het adres zelf staat alleen
-- bij Stripe), claim_notified_at (mail "Maak je Bingr-account"), claimed_at (gekoppeld aan een account). Herhaalbaar.
alter table public.billing_purchases
  add column if not exists provider                      text not null default 'stripe',
  add column if not exists apple_original_transaction_id text,
  add column if not exists apple_transaction_id          text,
  add column if not exists environment                   text,
  add column if not exists claim_token_hash              text,
  add column if not exists claim_expires_at              timestamptz,
  add column if not exists claim_email_hash              text,
  add column if not exists claim_notified_at               timestamptz,
  add column if not exists claimed_at                    timestamptz;
alter table public.billing_purchases alter column stripe_session_id drop not null;
alter table public.billing_purchases drop constraint if exists billing_purchases_provider_check;
alter table public.billing_purchases add constraint billing_purchases_provider_check check (
  (provider = 'stripe' and stripe_session_id is not null and apple_original_transaction_id is null)
  or (provider = 'apple' and apple_original_transaction_id is not null and stripe_session_id is null));
alter table public.billing_purchases drop constraint if exists billing_purchases_apple_check;
alter table public.billing_purchases add constraint billing_purchases_apple_check check (
  (apple_original_transaction_id is null or apple_original_transaction_id ~ '^[0-9]{1,32}$')
  and (apple_transaction_id is null or apple_transaction_id ~ '^[0-9]{1,32}$')
  and (environment is null or environment in ('live', 'test')));
alter table public.billing_purchases drop constraint if exists billing_purchases_claim_check;
alter table public.billing_purchases add constraint billing_purchases_claim_check check (
  (claim_token_hash is null or claim_token_hash ~ '^[0-9a-f]{64}$') and (claim_email_hash is null or claim_email_hash ~ '^[0-9a-f]{64}$'));
create unique index if not exists billing_purchases_apple_orig_key on public.billing_purchases (apple_original_transaction_id);
create unique index if not exists billing_purchases_claim_token_key on public.billing_purchases (claim_token_hash);
create index if not exists billing_purchases_claim_email_idx on public.billing_purchases (claim_email_hash) where user_id is null and claim_email_hash is not null;
create index if not exists billing_purchases_provider_idx on public.billing_purchases (provider, paid_at);
-- terugbetaling door Apple (REFUND/REVOKE): één rij per transactie, id apl_<transactie-id>
alter table public.billing_refunds drop constraint if exists billing_refunds_id_check;
alter table public.billing_refunds add constraint billing_refunds_id_check
  check (id ~ '^(re|pyr|dp|du|ch|py|apl)_[A-Za-z0-9_]+$' and char_length(id) <= 255);
-- verwerkte App Store Server Notifications (notificationUUID), alleen type en resultaat; na 90 dagen weg (bingr_billing_cleanup)
create table if not exists public.billing_apple_events (
  id         uuid primary key,
  type       text not null,
  result     text,
  created_at timestamptz not null default now()
);
alter table public.billing_apple_events enable row level security;
revoke all on public.billing_apple_events from anon, authenticated;
-- <<< unittest billing

-- build 97: beheer (functie admin in LRvdLinden/bingr-beheer). Tokenversie: elk beheer-token draagt de versie v; de functie
-- admin vergelijkt die bij elk verzoek met deze rij. "Overal uitloggen" (actie logout_all) verhoogt de versie, en een ander
-- wachtwoord ook vanzelf: pw_hash is een sleutel-hash (HMAC met de service-role-sleutel) van BINGR_ADMIN_PASSWORD, nooit het
-- wachtwoord zelf. Eén rij (id = 1); alleen de service role.
create table if not exists public.admin_token_state (
  id         int primary key default 1 check (id = 1),
  version    int not null default 1,
  pw_hash    text,
  updated_at timestamptz not null default now()
);
alter table public.admin_token_state enable row level security;
revoke all on public.admin_token_state from anon, authenticated;
insert into public.admin_token_state (id) values (1) on conflict do nothing;

-- build 97: huidige tokenversie; is het wachtwoord (p_pw_hash) anders dan het opgeslagen, dan eerst de versie ophogen
-- (alle bestaande tokens vervallen). Gewoonlijk alleen een lees-actie zonder slot.
create or replace function public.bingr_admin_token_version(p_pw_hash text) returns int
language plpgsql security definer set search_path = public as $$
declare r public.admin_token_state%rowtype;
begin
  select * into r from public.admin_token_state where id = 1;
  if found and (p_pw_hash is null or r.pw_hash = p_pw_hash) then return r.version; end if;
  insert into public.admin_token_state (id) values (1) on conflict do nothing;
  select * into r from public.admin_token_state where id = 1 for update;
  if p_pw_hash is null or r.pw_hash = p_pw_hash then return r.version; end if;
  if r.pw_hash is null then
    update public.admin_token_state set pw_hash = p_pw_hash, updated_at = now() where id = 1;
    return r.version;
  end if;
  update public.admin_token_state set version = version + 1, pw_hash = p_pw_hash, updated_at = now() where id = 1
  returning version into r.version;
  return r.version;
end $$;
-- build 97: overal uitloggen: versie + 1, alle beheer-tokens (web en app) vervallen meteen
create or replace function public.bingr_admin_logout_all() returns int
language plpgsql security definer set search_path = public as $$
declare v int;
begin
  insert into public.admin_token_state (id) values (1) on conflict do nothing;
  update public.admin_token_state set version = version + 1, updated_at = now() where id = 1 returning version into v;
  return v;
end $$;
revoke all on function public.bingr_admin_token_version(text) from public, anon, authenticated;
revoke all on function public.bingr_admin_logout_all() from public, anon, authenticated;
grant execute on function public.bingr_admin_token_version(text) to service_role;
grant execute on function public.bingr_admin_logout_all() to service_role;

-- build 97: bulkmail per ontvanger bijhouden. bingr_announce_claim schoof de cursor meteen door: stopte de functie midden
-- in een batch, dan kreeg de rest van die batch nooit een mail. Nu krijgt elke geclaimde ontvanger een rij 'sending' met
-- tijdstip; na elke verzonden mail zet bingr_announce_mark hem op 'sent' of 'failed' (en telt mee). Een rij die langer dan
-- 10 minuten op 'sending' staat (functie gestopt), komt in een volgende batch opnieuw aan de beurt. 'skipped' = intussen
-- afgemeld of zonder bevestigd adres. Gaat mee met het bericht (en met het account).
create table if not exists public.announcement_sends (
  announcement_id uuid not null references public.announcements(id) on delete cascade,
  user_id         uuid not null references auth.users(id) on delete cascade,
  state           text not null default 'sending' check (state in ('sending', 'sent', 'failed', 'skipped')),
  claimed_at      timestamptz not null default now(),
  done_at         timestamptz,
  primary key (announcement_id, user_id)
);
create index if not exists announcement_sends_sending_idx on public.announcement_sends (announcement_id, claimed_at) where state = 'sending';
alter table public.announcement_sends enable row level security;
revoke all on public.announcement_sends from anon, authenticated;

-- build 97: volgende batch: eerst vastgelopen rijen (> 10 min 'sending'), dan nieuwe ontvangers vanaf de cursor.
-- -> {items:[{id,email,lang,first_name}], done, busy}. busy = er lopen nog verzendingen van een andere aanroep (even wachten).
-- Klaar (email_done_at) pas als de cursor op is en niemand meer op 'sending' staat.
create or replace function public.bingr_announce_take(p_id uuid, p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare a record; n int := greatest(least(coalesce(p_batch, 25), 100), 1); ids uuid[] := '{}'; more uuid[]; last_id uuid; rows jsonb;
begin
  select * into a from public.announcements where id = p_id for update;
  if not found or not a.email or a.email_done_at is not null then
    return jsonb_build_object('items', '[]'::jsonb, 'done', true, 'busy', false);
  end if;
  -- 1. vastgelopen rijen opnieuw claimen
  with s as (
    select user_id from public.announcement_sends
    where announcement_id = p_id and state = 'sending' and claimed_at < now() - interval '10 minutes'
    order by claimed_at limit n for update skip locked),
  u as (
    update public.announcement_sends x set claimed_at = now() from s
    where x.announcement_id = p_id and x.user_id = s.user_id returning x.user_id)
  select coalesce(array_agg(u.user_id), '{}') into ids from u;
  -- 2. aanvullen met nieuwe ontvangers vanaf de cursor
  if coalesce(array_length(ids, 1), 0) < n then
    select coalesce(array_agg(r.id order by r.id), '{}'), max(r.id::text)::uuid into more, last_id from (
      select u.id from auth.users u
      where u.email is not null and u.email_confirmed_at is not null
        and (a.email_cursor is null or u.id > a.email_cursor)
        and not exists (select 1 from public.account_email_prefs p where p.user_id = u.id and p.email_opt_out)
      order by u.id limit n - coalesce(array_length(ids, 1), 0)) r;
    if last_id is not null then
      insert into public.announcement_sends (announcement_id, user_id) select p_id, x from unnest(more) x
      on conflict (announcement_id, user_id) do nothing;
      update public.announcements set email_cursor = last_id where id = p_id;
      ids := ids || more;
    end if;
  end if;
  -- intussen afgemeld of zonder bevestigd adres: overslaan
  update public.announcement_sends s set state = 'skipped', done_at = now()
  where s.announcement_id = p_id and s.user_id = any(ids) and s.state = 'sending'
    and not exists (select 1 from auth.users u where u.id = s.user_id and u.email is not null and u.email_confirmed_at is not null
                    and not exists (select 1 from public.account_email_prefs p where p.user_id = u.id and p.email_opt_out));
  -- first_name: voor de aanhef "Hoi <voornaam>," in de mail (beheer)
  select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', u.raw_user_meta_data->>'lang',
    'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), '')) order by u.id) into rows
  from auth.users u join public.announcement_sends s on s.user_id = u.id and s.announcement_id = p_id and s.state = 'sending'
  where u.id = any(ids);
  if rows is not null then return jsonb_build_object('items', rows, 'done', false, 'busy', false); end if;
  if exists (select 1 from public.announcement_sends where announcement_id = p_id and state = 'sending') then
    return jsonb_build_object('items', '[]'::jsonb, 'done', false, 'busy', true);
  end if;
  update public.announcements set email_done_at = now() where id = p_id;
  return jsonb_build_object('items', '[]'::jsonb, 'done', true, 'busy', false);
end $$;
-- build 97: resultaat per ontvanger (na elke mail): 'sending' -> 'sent' / 'failed', en de tellers van het bericht.
-- Alleen rijen die nog op 'sending' staan tellen (dubbel melden telt niet dubbel). -> zelfde vorm als bingr_announce_report.
create or replace function public.bingr_announce_mark(p_id uuid, p_sent uuid[], p_failed uuid[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int;
begin
  update public.announcement_sends set state = 'sent', done_at = now()
  where announcement_id = p_id and state = 'sending' and user_id = any(coalesce(p_sent, '{}'));
  get diagnostics ns = row_count;
  update public.announcement_sends set state = 'failed', done_at = now()
  where announcement_id = p_id and state = 'sending' and user_id = any(coalesce(p_failed, '{}'));
  get diagnostics nf = row_count;
  return public.bingr_announce_report(p_id, ns, nf);
end $$;
revoke all on function public.bingr_announce_take(uuid, int) from public, anon, authenticated;
revoke all on function public.bingr_announce_mark(uuid, uuid[], uuid[]) from public, anon, authenticated;
grant execute on function public.bingr_announce_take(uuid, int) to service_role;
grant execute on function public.bingr_announce_mark(uuid, uuid[], uuid[]) to service_role;

-- ---- Voor- en achternaam van het account (user_metadata first_name / last_name) ----
-- De apps en sites vragen ze bij het aanmaken van een account (docs/ACCOUNT.md); bestaande accounts vult de eigenaar in via
-- het beheer. Mails beginnen dan met "Hoi <voornaam>," (functies support, status en admin; accountmails via {{ .Data.first_name }}).
-- Opschonen zoals de apps en sites (BingrAuth.cleanName, Account.cleanName, personName() in functions/_shared/layout.ts):
-- stuurtekens en < > weg, witruimte samengevoegd, getrimd, max. 50 tekens; leeg = geen naam.
-- >>> unittest person-name
create or replace function public.bingr_clean_person_name(p text) returns text
language sql immutable set search_path = public as $$
  select nullif(btrim(left(btrim(regexp_replace(regexp_replace(coalesce(p, ''), '[\x01-\x1f\x7f<>]', '', 'g'), '\s+', ' ', 'g')), 50)), '')
$$;
-- build 134: naamregel, ook gebruikt door de hook bingr_before_user_created: link of e-mailadres (://, www., @), < of >,
-- of langer dan 50 tekens.
create or replace function public.bingr_person_name_invalid(p text) returns boolean
language sql immutable set search_path = public as $$
  select p is not null and (p ~* '(://|www\.|@|<|>)' or char_length(btrim(regexp_replace(p, '\s+', ' ', 'g'))) > 50)
$$;
revoke all on function public.bingr_person_name_invalid(text) from public, anon, authenticated;
-- Trigger op auth.users: naam opschonen bij het opslaan, en weigeren als er een link, e-mailadres of HTML in staat of hij
-- langer is dan 50 tekens (de accountmail bij het aanmaken toont de naam al, ook voor een adres dat nog niet bevestigd is).
-- Build 138: haalt ook hp en fill_ms (honeypot en tijdmeting van de webformulieren, alleen voor de hook) uit de metadata.
-- De apps en sites sturen alleen opgeschoonde namen; een geweigerde naam geeft bij Supabase Auth een foutmelding (geen account).
-- Foutcode PT400 (build 136; was 22023 = HTTP 500): Supabase Auth geeft een SQLSTATE "PTnnn" door als HTTP-status nnn, met
-- {code:"PT400", message, detail (= first_name/last_name), hint:"bingr_invalid_name"}. Dat geldt alleen voor aanroepen zonder
-- header X-Supabase-Api-Version (curl, URLSession, OkHttp); supabase-js stuurt "2024-01-01" en krijgt van Auth altijd 500
-- "Error updating user" (unexpected_failure). Zie docs/ACCOUNT.md, "Voor- en achternaam".
create or replace function public.bingr_user_names() returns trigger
language plpgsql security definer set search_path = public as $$
declare k text; raw jsonb; v text; c text;
begin
  if new.raw_user_meta_data is null or jsonb_typeof(new.raw_user_meta_data) <> 'object' then return new; end if;
  -- build 138: honeypot en tijdmeting van de webformulieren zijn alleen voor de hook bingr_before_user_created; niet bewaren
  new.raw_user_meta_data := new.raw_user_meta_data - 'hp' - 'fill_ms';
  foreach k in array array['first_name', 'last_name'] loop
    raw := new.raw_user_meta_data -> k;
    continue when raw is null;
    continue when tg_op = 'UPDATE' and raw is not distinct from (old.raw_user_meta_data -> k);
    if jsonb_typeof(raw) = 'null' then new.raw_user_meta_data := new.raw_user_meta_data - k; continue; end if;
    v := case when jsonb_typeof(raw) = 'string' then raw #>> '{}' end;
    if v is null or public.bingr_person_name_invalid(v) then
      raise exception 'Names cannot contain links, email addresses or HTML.'
        using errcode = 'PT400', detail = k, hint = 'bingr_invalid_name';
    end if;
    c := public.bingr_clean_person_name(v);
    new.raw_user_meta_data := case when c is null then new.raw_user_meta_data - k else jsonb_set(new.raw_user_meta_data, array[k], to_jsonb(c)) end;
  end loop;
  return new;
end $$;
revoke all on function public.bingr_user_names() from public, anon, authenticated;
drop trigger if exists bingr_user_names on auth.users;
create trigger bingr_user_names before insert or update of raw_user_meta_data on auth.users
  for each row execute function public.bingr_user_names();
-- <<< unittest person-name
-- Voornamen bij e-mailadressen (functie status: abonnees hebben geen account-id). Alleen bevestigde accounts met een naam;
-- max. 200 adressen per aanroep; alleen voor de service role.
create or replace function public.bingr_first_names(p_emails text[]) returns table(email text, first_name text)
language sql stable security definer set search_path = public, auth as $$
  select lower(u.email)::text, public.bingr_clean_person_name(u.raw_user_meta_data->>'first_name')
  from auth.users u
  where u.email = any (array(select lower(e) from unnest(coalesce(p_emails, '{}'::text[])) e limit 200))
    and u.email_confirmed_at is not null
    and public.bingr_clean_person_name(u.raw_user_meta_data->>'first_name') is not null
$$;
revoke all on function public.bingr_first_names(text[]) from public, anon, authenticated;
grant execute on function public.bingr_first_names(text[]) to service_role;

-- ============================================================================================================
-- Pushmeldingen (docs/PUSH.md): APNs, FCM en Web Push via de Edge Function `push`. Alleen de service role (de functie)
-- leest en schrijft hierin; RLS staat aan zonder policies en anon/authenticated hebben geen rechten.
create table if not exists public.push_devices (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  device_id   text not null,
  platform    text not null,
  channel     text not null check (channel in ('apns', 'fcm', 'webpush')),
  token       text not null,
  lang        text not null default 'en',
  tz          text,
  app_version text,
  app_build   int,
  sandbox     boolean not null default false,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  last_error  text,
  unique (user_id, device_id),
  unique (channel, token)
);
alter table public.push_devices enable row level security;
revoke all on public.push_devices from anon, authenticated;

-- Eén rij per bericht. dedup_key: release:<groep>:<build> (één releasemelding per build) of reminder:<account>:<herinnering-id>.
-- counts = {queued, sent, failed, invalid, errors:{code: aantal}}, bijgewerkt na elke batch (bingr_push_refresh).
create table if not exists public.push_messages (
  id             bigint generated always as identity primary key,
  kind           text not null check (kind in ('release', 'admin', 'reminder')),
  title_nl       text,
  body_nl        text,
  title_en       text,
  body_en        text,
  url            text,
  payload        jsonb not null default '{}'::jsonb,
  target         jsonb not null default '{}'::jsonb,
  platform_group text,
  build          int,
  dedup_key      text unique,
  devices        int not null default 0,
  counts         jsonb not null default '{}'::jsonb,
  created_at     timestamptz not null default now(),
  created_by     text,
  finished_at    timestamptz
);
create index if not exists push_messages_kind_idx on public.push_messages (kind, id desc);
alter table public.push_messages enable row level security;
revoke all on public.push_messages from anon, authenticated;

-- Eén rij per bericht per apparaat; uniek per (bericht, apparaat), dus ook per (herinnering, apparaat).
-- state: queued -> (sending) -> sent | failed | invalid (token verlopen, apparaat opgeruimd).
create table if not exists public.push_deliveries (
  id          bigint generated always as identity primary key,
  message_id  bigint not null references public.push_messages(id) on delete cascade,
  device_ref  bigint references public.push_devices(id) on delete set null,
  user_id     uuid references auth.users(id) on delete cascade,
  platform    text not null,
  channel     text not null,
  state       text not null default 'queued' check (state in ('queued', 'sending', 'sent', 'failed', 'invalid')),
  attempts    int not null default 0,
  error       text,
  claimed_at  timestamptz,
  next_at     timestamptz,
  sent_at     timestamptz,
  created_at  timestamptz not null default now(),
  unique (message_id, device_ref)
);
create index if not exists push_deliveries_open_idx on public.push_deliveries (id) where state in ('queued', 'sending');
create index if not exists push_deliveries_msg_idx on public.push_deliveries (message_id, state);
create index if not exists push_deliveries_dev_idx on public.push_deliveries (device_ref);
alter table public.push_deliveries enable row level security;
revoke all on public.push_deliveries from anon, authenticated;

-- Apparaat uit het account verwijderd (device-auth remove_device, beheer): zijn push-registratie gaat mee.
-- Account verwijderd: cascade via auth.users.
create or replace function public.bingr_push_device_removed() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.push_devices where user_id = old.user_id and device_id = old.device_id;
  return old;
end $$;
revoke all on function public.bingr_push_device_removed() from public, anon, authenticated;
drop trigger if exists bingr_push_device_removed on public.account_devices;
create trigger bingr_push_device_removed after delete on public.account_devices
  for each row execute function public.bingr_push_device_removed();

-- Apparaten van de doelgroep in de wachtrij zetten (idempotent). p_below_build: alleen app_build < build (onbekend telt als 0).
create or replace function public.bingr_push_enqueue(p_message bigint, p_all boolean, p_accounts uuid[], p_platforms text[], p_below_build int)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into public.push_deliveries (message_id, device_ref, user_id, platform, channel)
  select p_message, d.id, d.user_id, d.platform, d.channel
  from public.push_devices d
  where (coalesce(p_all, false) or p_accounts is not null or p_platforms is not null)
    and (p_accounts is null or d.user_id = any (p_accounts))
    and (p_platforms is null or d.platform = any (p_platforms))
    and (p_below_build is null or coalesce(d.app_build, 0) < p_below_build)
  on conflict (message_id, device_ref) do nothing;
  get diagnostics n = row_count;
  update public.push_messages set devices = devices + n, finished_at = null where id = p_message and n > 0;
  return n;
end $$;

-- Een batch claimen (skip locked: twee gelijktijdige aanroepen pakken nooit dezelfde rij). Een rij die langer dan 3 minuten
-- op 'sending' staat (functie afgebroken) komt opnieuw aan de beurt.
create or replace function public.bingr_push_claim(p_limit int, p_message bigint default null)
returns table (id bigint, message_id bigint, device_ref bigint, attempts int)
language plpgsql security definer set search_path = public as $$
begin
  return query
  with c as (
    select q.id from public.push_deliveries q
    where ((q.state = 'queued' and (q.next_at is null or q.next_at <= now()))
           or (q.state = 'sending' and q.claimed_at < now() - interval '3 minutes'))
      and (p_message is null or q.message_id = p_message)
    order by q.id
    limit greatest(1, least(coalesce(p_limit, 200), 1000))
    for update skip locked
  )
  update public.push_deliveries d set state = 'sending', claimed_at = now(), attempts = d.attempts + 1
  from c where d.id = c.id
  returning d.id, d.message_id, d.device_ref, d.attempts;
end $$;

-- Tellingen per bericht bijwerken (en finished_at zodra niets meer wacht).
create or replace function public.bingr_push_refresh(p_ids bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.push_messages m set
    counts = s.counts,
    finished_at = case when (s.counts->>'queued')::int = 0 then coalesce(m.finished_at, now()) else null end
  from (
    select m2.id,
      jsonb_build_object(
        'queued',  count(d.id) filter (where d.state in ('queued', 'sending')),
        'sent',    count(d.id) filter (where d.state = 'sent'),
        'failed',  count(d.id) filter (where d.state = 'failed'),
        'invalid', count(d.id) filter (where d.state = 'invalid'),
        'errors',  coalesce((select jsonb_object_agg(e.error, e.n) from (
                     select d2.error, count(*) n from public.push_deliveries d2
                     where d2.message_id = m2.id and d2.error is not null and d2.state in ('failed', 'invalid')
                     group by d2.error order by count(*) desc limit 10) e), '{}'::jsonb)
      ) counts
    from public.push_messages m2 left join public.push_deliveries d on d.message_id = m2.id
    where m2.id = any (p_ids)
    group by m2.id
  ) s
  where m.id = s.id;
$$;

-- Resultaten van een batch in één keer verwerken: [{id, state, error, tok?}] (state sent|failed|invalid|queued).
-- invalid: het apparaat (token) wordt verwijderd; de bezorging blijft staan voor de telling.
create or replace function public.bingr_push_finish(p_results jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare ids bigint[];
begin
  with r as (select * from jsonb_to_recordset(coalesce(p_results, '[]'::jsonb)) as x(id bigint, state text, error text))
  update public.push_deliveries d set
    state = case when r.state in ('sent', 'failed', 'invalid', 'queued') then r.state else 'failed' end,
    error = left(r.error, 120),
    sent_at = case when r.state = 'sent' then now() else d.sent_at end,
    -- tijdelijke fout: opnieuw met oplopende wachttijd (na poging 1: 1 min, 2: 5 min, 3: 15 min, daarna 1 uur; max. 5 pogingen,
    -- MAX_ATTEMPTS in functions/push/logic.ts)
    next_at = case when r.state = 'queued' then now() + case when d.attempts <= 1 then interval '1 minute' when d.attempts = 2 then interval '5 minutes'
                                                             when d.attempts = 3 then interval '15 minutes' else interval '1 hour' end else null end,
    claimed_at = null
  from r where d.id = r.id;
  update public.push_devices p set last_error = left(x.error, 120)
  from public.push_deliveries d, jsonb_to_recordset(coalesce(p_results, '[]'::jsonb)) as x(id bigint, state text, error text)
  where d.id = x.id and p.id = d.device_ref and x.state = 'failed';
  -- alleen als de token intussen niet vernieuwd is (tok = de token waarmee verstuurd is)
  delete from public.push_devices p using public.push_deliveries d, jsonb_to_recordset(coalesce(p_results, '[]'::jsonb)) as x(id bigint, state text, error text, tok text)
  where d.id = x.id and p.id = d.device_ref and x.state = 'invalid' and p.token = x.tok;
  select array_agg(distinct d.message_id) into ids from public.push_deliveries d
  where d.id in (select (e->>'id')::bigint from jsonb_array_elements(coalesce(p_results, '[]'::jsonb)) e);
  if ids is not null then perform public.bingr_push_refresh(ids); end if;
end $$;

-- Accounts met minstens één push-apparaat (voor de herinneringen in de cron), in pagina's.
create or replace function public.bingr_push_users(p_after uuid default null, p_limit int default 500) returns table (user_id uuid)
language sql stable security definer set search_path = public as $$
  select distinct d.user_id from public.push_devices d
  where p_after is null or d.user_id > p_after
  order by d.user_id limit greatest(1, least(coalesce(p_limit, 500), 2000));
$$;

-- Opruimen (dagelijks, pg_cron bingr-push-cleanup): herinneringsberichten na 3 dagen, overige berichten na 400 dagen,
-- details per apparaat na 30 dagen (de tellingen blijven op het bericht), apparaten die 270 dagen niet registreerden.
create or replace function public.bingr_push_cleanup() returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.push_messages where kind = 'reminder' and created_at < now() - interval '3 days';
  delete from public.push_messages where created_at < now() - interval '400 days';
  delete from public.push_deliveries where created_at < now() - interval '30 days' and state not in ('queued', 'sending');
  delete from public.push_devices where updated_at < now() - interval '270 days';
  -- build 133: verwerkte Stripe-events na 90 dagen (de aankopen zelf blijven)
  if to_regclass('public.billing_events') is not null then delete from public.billing_events where created_at < now() - interval '90 days'; end if;
end $$;

revoke all on function public.bingr_push_enqueue(bigint, boolean, uuid[], text[], int) from public, anon, authenticated;
revoke all on function public.bingr_push_claim(int, bigint) from public, anon, authenticated;
revoke all on function public.bingr_push_refresh(bigint[]) from public, anon, authenticated;
revoke all on function public.bingr_push_finish(jsonb) from public, anon, authenticated;
revoke all on function public.bingr_push_users(uuid, int) from public, anon, authenticated;
revoke all on function public.bingr_push_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_push_enqueue(bigint, boolean, uuid[], text[], int) to service_role;
grant execute on function public.bingr_push_claim(int, bigint) to service_role;
grant execute on function public.bingr_push_refresh(bigint[]) to service_role;
grant execute on function public.bingr_push_finish(jsonb) to service_role;
grant execute on function public.bingr_push_users(uuid, int) to service_role;
grant execute on function public.bingr_push_cleanup() to service_role;

-- ============================================================================================================
-- Build 117: pushdiensten op de statuspagina (groep Server). Eén keer klaargezet; daarna beslist het beheer (tab Status).
-- push       = de eigen functie push (actie vapid_key moet de publieke Web Push-sleutel geven)
-- push-apple = pushdienst voor iPhone, iPad en Mac (api.push.apple.com bereikbaar via HTTPS; elk HTTP-antwoord = up)
-- push-android = pushdienst voor Android en de webspeler in Chrome (fcm.googleapis.com bereikbaar)
insert into public.status_monitors (id, name_nl, name_en, grp, kind, target, keyword, interval_min, public, enabled, builtin, sort) values
  ('push',         'Pushmeldingen',                  'Push notifications',                'server', 'push',  '',                              null, 5, true, true, true, 70),
  ('push-apple',   'Pushmeldingen Apple-apparaten',  'Push notifications Apple devices',  'server', 'reach', 'https://api.push.apple.com/',   null, 5, true, true, true, 72),
  ('push-android', 'Pushmeldingen Android',          'Push notifications Android',        'server', 'reach', 'https://fcm.googleapis.com/',   null, 5, true, true, true, 74)
on conflict (id) do nothing;

-- ============================================================================================================
-- Pushmeldingen naar de beheer-app Bingr Beheer (bundle nl.lrvdlinden.bingr.beheer; iOS, iPadOS en Mac via Catalyst, APNs).
-- docs/PUSH.md, "Beheer-app". De functie admin (bingr-beheer) upsert apparaten met de service role op device_id; de cron van
-- de functie push leest ze en verstuurt (tickets, antwoorden, builds, status). Geen accounts: alleen beheerders hebben de app.
create table if not exists public.admin_push_devices (
  id          bigint generated always as identity primary key,
  device_id   text not null unique,
  token       text not null unique,
  platform    text not null check (platform in ('ios', 'ipados', 'macos')),
  sandbox     boolean not null default false,
  prefs       jsonb not null default '{"tickets":true,"replies":true,"builds":true,"status":true}'::jsonb,
  app_build   int,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  last_error  text
);
alter table public.admin_push_devices enable row level security;
revoke all on public.admin_push_devices from anon, authenticated;

-- Watermerken (één rij, id = 1): wat de beheer-app al gemeld kreeg. Ontbreekt de rij of een veld, dan zet de cron het op de
-- huidige stand zonder te melden (geen stortvloed aan oude meldingen). builds = {platform: build}, monitors =
-- {monitor-id: {s: "up"|"down", since}}; builds_checked_at = laatste keer dat het manifest is opgehaald (hoogstens elke 5 min).
create table if not exists public.admin_push_state (
  id                 int primary key default 1 check (id = 1),
  last_ticket_number bigint,
  last_message_id    bigint,
  builds             jsonb,
  monitors           jsonb,
  builds_checked_at  timestamptz,
  updated_at         timestamptz not null default now()
);
alter table public.admin_push_state add column if not exists builds_checked_at timestamptz;
-- build 133: watermerk voor "Nieuwe Lifetime-aankoop" (billing_purchases.paid_at)
alter table public.admin_push_state add column if not exists last_purchase_at timestamptz;
alter table public.admin_push_state enable row level security;
revoke all on public.admin_push_state from anon, authenticated;

-- ---- Nieuwsbrief (functie newsletter, docs/NEWSLETTER.md) ----
-- Zondag 09:00 (Europe/Amsterdam, één keer per week; tot build 199 ook woensdag 18:00) "wat is nieuw aan films en series" naar ingeschreven leden.
-- Ingeschreven = bevestigd e-mailadres, niet geblokkeerd, geen email_opt_out en geen newsletter_opt_out. Nieuwe accounts
-- zijn automatisch ingeschreven (geen rij in account_email_prefs = ingeschreven). Het beheer (bingr-beheer) leest en zet
-- account_email_prefs.newsletter_opt_out rechtstreeks.
alter table public.account_email_prefs add column if not exists newsletter_opt_out boolean not null default false;

-- Aan/uit (één rij, id = 1). Standaard UIT: de cron verstuurt niets zolang enabled = false.
create table if not exists public.newsletter_settings (
  id         int primary key default 1 check (id = 1),
  enabled    boolean not null default false,
  updated_at timestamptz not null default now()
);
insert into public.newsletter_settings (id) values (1) on conflict (id) do nothing;
-- Secties aan/uit (beheer, actie set_sections): Top 10 deze week en Populair. Standaard aan.
alter table public.newsletter_settings add column if not exists show_top10 boolean not null default true;
alter table public.newsletter_settings add column if not exists show_popular boolean not null default true;
-- Maandoverzicht "Volgende maand op Bingr" (laatste dag van de maand 18:00 Amsterdam) aan/uit (beheer, set_sections monthly).
-- Standaard aan; verstuurt alleen als de nieuwsbrief zelf ook aan staat (enabled).
alter table public.newsletter_settings add column if not exists show_monthly boolean not null default true;
alter table public.newsletter_settings enable row level security;
revoke all on public.newsletter_settings from anon, authenticated;

-- Eén rij per editie (edition_key uniek, bv. 2026-10-18-sun): de inhoud per taal ({nl:{featured,fresh,soon,popular,top10}, en:…})
-- wordt bij het aanmaken vastgelegd, zodat iedereen dezelfde mail krijgt en de volgende edities kunnen ontdubbelen.
-- cursor = laatste account-id dat aan de wachtrij is toegevoegd.
create table if not exists public.newsletter_editions (
  id          bigint generated always as identity primary key,
  edition_key text not null unique,
  created_at  timestamptz not null default now(),
  content     jsonb not null,
  recipients  int not null default 0,
  sent        int not null default 0,
  failed      int not null default 0,
  cursor      uuid,
  finished_at timestamptz
);
create index if not exists newsletter_editions_created_idx on public.newsletter_editions (created_at desc);
-- Soort editie: 'weekly' (nieuwsbrief, sleutel 2026-10-18-sun) of 'monthly' (maandoverzicht, sleutel = de maand waar hij over
-- gaat, bv. 2026-11; edition_key uniek = één maandeditie per maand). Zelfde ontvangers en wachtrij (newsletter_deliveries).
alter table public.newsletter_editions add column if not exists kind text not null default 'weekly';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'newsletter_editions_kind_check') then
    alter table public.newsletter_editions add constraint newsletter_editions_kind_check check (kind in ('weekly', 'monthly'));
  end if;
end $$;
alter table public.newsletter_editions enable row level security;
revoke all on public.newsletter_editions from anon, authenticated;

-- Per (editie, account) één rij: nooit twee mails van dezelfde editie naar hetzelfde account. 'queued' = tijdelijke
-- SMTP-fout, later opnieuw (max. 3 pogingen); een rij die langer dan 30 minuten op 'sending' staat (functie gestopt
-- tijdens het versturen) wordt 'failed' en NIET opnieuw verstuurd (dan liever een mail te weinig dan dubbel).
create table if not exists public.newsletter_deliveries (
  edition_id bigint not null references public.newsletter_editions(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  state      text not null default 'sending' check (state in ('queued', 'sending', 'sent', 'failed', 'skipped')),
  attempts   int not null default 1,
  claimed_at timestamptz not null default now(),
  done_at    timestamptz,
  primary key (edition_id, user_id)
);
create index if not exists newsletter_deliveries_open_idx on public.newsletter_deliveries (edition_id, state) where state in ('queued', 'sending');
alter table public.newsletter_deliveries enable row level security;
revoke all on public.newsletter_deliveries from anon, authenticated;

-- Ingeschreven voor de nieuwsbrief?
create or replace function public.bingr_news_subscribed(p_user uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select exists (select 1 from auth.users u
    where u.id = p_user and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null
      and (u.banned_until is null or u.banned_until <= now())
      and not exists (select 1 from public.account_email_prefs p where p.user_id = u.id and (p.email_opt_out or p.newsletter_opt_out)));
$$;
-- Aantal ingeschreven ontvangers per taal (nl = lang leeg of nl*, anders en).
create or replace function public.bingr_news_recipients() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object('nl', count(*) filter (where l = 'nl'), 'en', count(*) filter (where l = 'en'), 'total', count(*)) from (
    select case when coalesce(u.raw_user_meta_data->>'lang', '') = '' or lower(u.raw_user_meta_data->>'lang') like 'nl%' then 'nl' else 'en' end as l
    from auth.users u
    where u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null
      and (u.banned_until is null or u.banned_until <= now())
      and not exists (select 1 from public.account_email_prefs p where p.user_id = u.id and (p.email_opt_out or p.newsletter_opt_out))) x;
$$;
-- Volgende batch van een editie -> {items:[{id,email,lang,first_name}], done, busy}. Eerst 'queued' (opnieuw proberen),
-- dan nieuwe ontvangers vanaf de cursor. Klaar (finished_at) als de cursor op is en niets meer open staat.
create or replace function public.bingr_news_take(p_edition bigint, p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare e record; n int := greatest(least(coalesce(p_batch, 50), 500), 1); ids uuid[] := '{}'; more uuid[]; last_id uuid; rows jsonb; f int;
begin
  select * into e from public.newsletter_editions where id = p_edition for update;
  if not found or e.finished_at is not null then return jsonb_build_object('items', '[]'::jsonb, 'done', true, 'busy', false); end if;
  -- vastgelopen verzendingen: failed (nooit opnieuw, kan al verstuurd zijn)
  update public.newsletter_deliveries set state = 'failed', done_at = now()
  where edition_id = p_edition and state = 'sending' and claimed_at < now() - interval '30 minutes';
  get diagnostics f = row_count;
  if f > 0 then update public.newsletter_editions set failed = failed + f where id = p_edition; end if;
  with s as (
    select user_id from public.newsletter_deliveries where edition_id = p_edition and state = 'queued'
    order by claimed_at limit n for update skip locked),
  u as (
    update public.newsletter_deliveries d set state = 'sending', claimed_at = now(), attempts = d.attempts + 1 from s
    where d.edition_id = p_edition and d.user_id = s.user_id returning d.user_id)
  select coalesce(array_agg(u.user_id), '{}') into ids from u;
  if coalesce(array_length(ids, 1), 0) < n then
    select coalesce(array_agg(r.id order by r.id), '{}'), max(r.id::text)::uuid into more, last_id from (
      select u.id from auth.users u
      where (e.cursor is null or u.id > e.cursor) and u.email is not null and u.email_confirmed_at is not null
      order by u.id limit n - coalesce(array_length(ids, 1), 0)) r;
    if last_id is not null then
      insert into public.newsletter_deliveries (edition_id, user_id) select p_edition, x from unnest(more) x
      on conflict (edition_id, user_id) do nothing;
      update public.newsletter_editions set cursor = last_id where id = p_edition;
      ids := ids || more;
    end if;
  end if;
  -- intussen afgemeld, geblokkeerd of zonder bevestigd adres: overslaan
  update public.newsletter_deliveries d set state = 'skipped', done_at = now()
  where d.edition_id = p_edition and d.user_id = any(ids) and d.state = 'sending' and not public.bingr_news_subscribed(d.user_id);
  select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', u.raw_user_meta_data->>'lang',
    'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), '')) order by u.id) into rows
  from auth.users u join public.newsletter_deliveries d on d.user_id = u.id and d.edition_id = p_edition and d.state = 'sending'
  where u.id = any(ids);
  if rows is not null then return jsonb_build_object('items', rows, 'done', false, 'busy', false); end if;
  if exists (select 1 from public.newsletter_deliveries where edition_id = p_edition and state = 'sending') then
    return jsonb_build_object('items', '[]'::jsonb, 'done', false, 'busy', true);
  end if;
  if coalesce(array_length(ids, 1), 0) > 0 or exists (select 1 from public.newsletter_deliveries where edition_id = p_edition and state = 'queued') then
    return jsonb_build_object('items', '[]'::jsonb, 'done', false, 'busy', false);
  end if;
  update public.newsletter_editions set finished_at = now() where id = p_edition;
  return jsonb_build_object('items', '[]'::jsonb, 'done', true, 'busy', false);
end $$;
-- Resultaat van een batch: sent / failed / retry (tijdelijke fout: terug naar 'queued', na 3 pogingen failed) / release
-- (niet aan toegekomen: terug naar 'queued' zonder dat het als poging telt).
create or replace function public.bingr_news_mark(p_edition bigint, p_sent uuid[], p_failed uuid[], p_retry uuid[], p_release uuid[] default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int; nr int;
begin
  update public.newsletter_deliveries set state = 'queued', attempts = greatest(attempts - 1, 0)
  where edition_id = p_edition and state = 'sending' and user_id = any(coalesce(p_release, '{}'));
  update public.newsletter_deliveries set state = 'sent', done_at = now()
  where edition_id = p_edition and state = 'sending' and user_id = any(coalesce(p_sent, '{}'));
  get diagnostics ns = row_count;
  update public.newsletter_deliveries set state = 'failed', done_at = now()
  where edition_id = p_edition and state = 'sending' and (user_id = any(coalesce(p_failed, '{}'))
    or (user_id = any(coalesce(p_retry, '{}')) and attempts >= 3));
  get diagnostics nf = row_count;
  update public.newsletter_deliveries set state = 'queued'
  where edition_id = p_edition and state = 'sending' and user_id = any(coalesce(p_retry, '{}'));
  get diagnostics nr = row_count;
  update public.newsletter_editions set sent = sent + ns, failed = failed + nf where id = p_edition;
  return jsonb_build_object('sent', ns, 'failed', nf, 'retry', nr);
end $$;
-- Opruimen: wachtrij van edities ouder dan 90 dagen weg (de tellers in newsletter_editions blijven).
create or replace function public.bingr_news_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.newsletter_deliveries d using public.newsletter_editions e
  where d.edition_id = e.id and e.created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.bingr_news_subscribed(uuid) from public, anon, authenticated;
revoke all on function public.bingr_news_recipients() from public, anon, authenticated;
revoke all on function public.bingr_news_take(bigint, int) from public, anon, authenticated;
revoke all on function public.bingr_news_mark(bigint, uuid[], uuid[], uuid[], uuid[]) from public, anon, authenticated;
revoke all on function public.bingr_news_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_news_subscribed(uuid) to service_role;
grant execute on function public.bingr_news_recipients() to service_role;
grant execute on function public.bingr_news_take(bigint, int) to service_role;
grant execute on function public.bingr_news_mark(bigint, uuid[], uuid[], uuid[], uuid[]) to service_role;
grant execute on function public.bingr_news_cleanup() to service_role;

-- ---- Maandrecap "Jouw maand op Bingr" (functie newsletter, docs/NEWSLETTER.md, sectie Maandrecap) ----
-- Persoonlijke mail op de 1e van de maand om 20:00 lokale tijd van het account, over de vorige maand (uit watch_month).
-- ALLEEN voor Lifetime (account_plans.plan = 'lifetime', ook legacy of gegeven door het beheer), met dezelfde opt-in en
-- afmelding als de nieuwsbrief (bingr_news_subscribed) en een eigen schakelaar show_recap (standaard aan). Per account en maand hooguit één rij
-- in recap_deliveries (primaire sleutel), dus nooit twee mails. 'queued' = tijdelijke SMTP-fout, later opnieuw (max. 3
-- pogingen); 'sending' langer dan 30 minuten = failed (niet opnieuw). Het beheer ziet alleen aantallen per maand.
-- >>> unittest recap
alter table public.newsletter_settings add column if not exists show_recap boolean not null default true;
create table if not exists public.recap_deliveries (
  user_id    uuid not null references auth.users(id) on delete cascade,
  month      text not null check (month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  state      text not null default 'sending' check (state in ('queued', 'sending', 'sent', 'failed', 'skipped')),
  reason     text check (reason is null or reason ~ '^[a-z0-9_]{1,40}$'),  -- korte code (smtp_550, stuck, empty, unsubscribed)
  attempts   int not null default 1,
  claimed_at timestamptz not null default now(),
  done_at    timestamptz,
  primary key (user_id, month)
);
create index if not exists recap_deliveries_month_idx on public.recap_deliveries (month, state);
-- Eenmalig: vullen uit account_watch_stats (per dag, sinds de start van de statistieken in oktober 2026), alleen Lifetime. Tijden zijn bij
-- benadering (eerste keer = laatste update van de vroegste dag min de kijktijd; laatste keer = laatste update), approx = true.
do $$ begin
  if not exists (select 1 from public.bingr_migrations where name = 'watch_month_seed_158') then
    with ep as (
      select s.user_id, s.profile_id, to_char(s.day, 'YYYY-MM') m, s.kind, s.item_key, array_agg(distinct e) eps
      from public.account_watch_stats s cross join lateral unnest(s.episodes) e
      where exists (select 1 from public.account_plans p where p.user_id = s.user_id and p.plan = 'lifetime') group by 1, 2, 3, 4, 5
    ), agg as (
      select user_id, profile_id, to_char(day, 'YYYY-MM') m, kind, item_key,
        (array_agg(title order by updated_at desc) filter (where title is not null))[1] t, sum(plays)::int p, sum(minutes) mi,
        min(updated_at - make_interval(secs => (least(minutes, 600) * 60)::double precision)) f, max(updated_at) l
      from public.account_watch_stats s where kind in ('movie', 'episode', 'live')
        and exists (select 1 from public.account_plans p where p.user_id = s.user_id and p.plan = 'lifetime') group by 1, 2, 3, 4, 5
    )
    insert into public.watch_month (user_id, profile_id, month, kind, item_key, title, plays, minutes, episodes, first_at, last_at, approx)
    select a.user_id, a.profile_id, a.m, a.kind, a.item_key, a.t, a.p, a.mi, coalesce(ep.eps[1:1000], '{}'::text[]), a.f, a.l, true
    from agg a left join ep on ep.user_id = a.user_id and ep.profile_id = a.profile_id and ep.m = a.m and ep.kind = a.kind and ep.item_key = a.item_key
    on conflict do nothing;
    insert into public.bingr_migrations (name) values ('watch_month_seed_158');
  end if;
end $$;
-- Upgrade naar Lifetime: de aggregatie begint nu, aangevuld met de laatste 8 dagen uit account_watch_stats (zoveel als het
-- kijklog bewaart; niets ouder terugrekenen). Bestaande maandrijen blijven (on conflict do nothing), approx = true.
create or replace function public.bingr_watch_month_upgrade() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.plan is distinct from 'lifetime' or (tg_op = 'UPDATE' and old.plan = 'lifetime') then return new; end if;
  with r as (
    select * from public.account_watch_stats
    where user_id = new.user_id and day >= current_date - 8 and kind in ('movie', 'episode', 'live')
  ), ep as (
    select r.profile_id, to_char(r.day, 'YYYY-MM') m, r.kind, r.item_key, array_agg(distinct e) eps
    from r cross join lateral unnest(r.episodes) e group by 1, 2, 3, 4
  ), agg as (
    select profile_id, to_char(day, 'YYYY-MM') m, kind, item_key,
      (array_agg(title order by updated_at desc) filter (where title is not null))[1] t, sum(plays)::int p, sum(minutes) mi,
      min(updated_at - make_interval(secs => (least(minutes, 600) * 60)::double precision)) f, max(updated_at) l
    from r group by 1, 2, 3, 4
  )
  insert into public.watch_month (user_id, profile_id, month, kind, item_key, title, plays, minutes, episodes, first_at, last_at, approx)
  select new.user_id, a.profile_id, a.m, a.kind, a.item_key, a.t, a.p, a.mi, coalesce(ep.eps[1:1000], '{}'::text[]), a.f, a.l, true
  from agg a left join ep on ep.profile_id = a.profile_id and ep.m = a.m and ep.kind = a.kind and ep.item_key = a.item_key
  on conflict do nothing;
  return new;
exception when others then
  raise warning 'watch_month upgrade: %', sqlstate;
  return new;
end $$;
revoke all on function public.bingr_watch_month_upgrade() from public, anon, authenticated;
drop trigger if exists watch_month_upgrade on public.account_plans;
create trigger watch_month_upgrade after insert or update of plan on public.account_plans
  for each row execute function public.bingr_watch_month_upgrade();

alter table public.recap_deliveries enable row level security;
revoke all on public.recap_deliveries from anon, authenticated;

-- Kandidaten voor de maanden p_months: ingeschreven, minstens 1 minuut gekeken in die maand, nog geen (afgeronde) rij in
-- recap_deliveries, en alleen Lifetime (een account dat terug is naar Gratis krijgt geen recap meer). Met tijdzone (laatst gezien in watch_month) en land
-- (account_country) voor de planning; de functie newsletter kiest wie het nu 20:00 is. In porties na p_after.
drop function if exists public.bingr_recap_candidates(text[], boolean, uuid, int);
create or replace function public.bingr_recap_candidates(p_months text[], p_after uuid, p_limit int)
returns jsonb language sql stable security definer set search_path = public, auth as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.user_id, 'month', x.month, 'tz', x.tz, 'country', x.country) order by x.user_id, x.month), '[]'::jsonb)
  from (
    select w.user_id, w.month,
      (select w2.tz from public.watch_month w2 where w2.user_id = w.user_id and w2.tz is not null order by w2.last_at desc limit 1) tz,
      (select c.country from public.account_country c where c.user_id = w.user_id) country
    from public.watch_month w
    where w.month = any(coalesce(p_months, '{}')) and (p_after is null or w.user_id > p_after)
      and not exists (select 1 from public.recap_deliveries d where d.user_id = w.user_id and d.month = w.month
                      and not (d.state = 'queued' and d.attempts < 3))
      and exists (select 1 from public.account_plans p where p.user_id = w.user_id and p.plan = 'lifetime')
      and public.bingr_news_subscribed(w.user_id)
    group by w.user_id, w.month
    having sum(w.minutes) >= 1
    order by w.user_id, w.month
    limit greatest(least(coalesce(p_limit, 500), 2000), 1)
  ) x;
$$;

-- Claimen (vóór het versturen): een nieuwe rij 'sending', of een 'queued' rij (opnieuw proberen) weer op 'sending'. Een
-- afgeronde rij (sent/failed/skipped) wordt nooit opnieuw geclaimd. Intussen afgemeld: skipped. -> [{id, email, lang,
-- first_name, display_name}] van wat nu verstuurd mag worden.
create or replace function public.bingr_recap_claim(p_month text, p_users uuid[]) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare ids uuid[]; out_rows jsonb;
begin
  update public.recap_deliveries set state = 'failed', reason = 'stuck', done_at = now()
  where state = 'sending' and claimed_at < now() - interval '30 minutes';
  with c as (
    insert into public.recap_deliveries as d (user_id, month)
    select u, p_month from unnest(coalesce(p_users, '{}')) u
    on conflict (user_id, month) do update set state = 'sending', attempts = d.attempts + 1, claimed_at = now(), reason = null
      where d.state = 'queued' and d.attempts < 3
    returning d.user_id)
  select coalesce(array_agg(user_id), '{}') into ids from c;
  update public.recap_deliveries d set state = 'skipped', reason = 'unsubscribed', done_at = now()
  where d.month = p_month and d.user_id = any(ids) and d.state = 'sending' and not public.bingr_news_subscribed(d.user_id);
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', u.raw_user_meta_data->>'lang',
      'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), ''),
      'display_name', nullif(btrim(coalesce(u.raw_user_meta_data->>'display_name', u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name')), ''))
      order by u.id), '[]'::jsonb) into out_rows
  from auth.users u join public.recap_deliveries d on d.user_id = u.id and d.month = p_month and d.state = 'sending'
  where u.id = any(ids);
  return out_rows;
end $$;

-- Resultaat: sent / failed (p_codes = korte foutcode per mislukte) / retry (tijdelijke fout: 'queued', na 3 pogingen failed) /
-- skipped (niets te tonen) / release (niet aan toegekomen: 'queued' zonder dat het als poging telt).
create or replace function public.bingr_recap_mark(p_month text, p_sent uuid[], p_failed uuid[], p_codes text[], p_retry uuid[],
  p_skipped uuid[], p_release uuid[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int; nr int; nk int;
begin
  update public.recap_deliveries set state = 'queued', attempts = greatest(attempts - 1, 0)
  where month = p_month and state = 'sending' and user_id = any(coalesce(p_release, '{}'));
  update public.recap_deliveries set state = 'sent', reason = null, done_at = now()
  where month = p_month and state = 'sending' and user_id = any(coalesce(p_sent, '{}'));
  get diagnostics ns = row_count;
  update public.recap_deliveries d set state = 'failed', done_at = now(),
    reason = coalesce((select c from unnest(coalesce(p_failed, '{}'), coalesce(p_codes, '{}')) x(u, c) where x.u = d.user_id and c ~ '^[a-z0-9_]{1,40}$' limit 1), 'smtp')
  where d.month = p_month and d.state = 'sending' and d.user_id = any(coalesce(p_failed, '{}'));
  get diagnostics nf = row_count;
  update public.recap_deliveries set state = 'failed', reason = 'retries', done_at = now()
  where month = p_month and state = 'sending' and user_id = any(coalesce(p_retry, '{}')) and attempts >= 3;
  update public.recap_deliveries set state = 'queued'
  where month = p_month and state = 'sending' and user_id = any(coalesce(p_retry, '{}'));
  get diagnostics nr = row_count;
  update public.recap_deliveries set state = 'skipped', reason = 'empty', done_at = now()
  where month = p_month and state = 'sending' and user_id = any(coalesce(p_skipped, '{}'));
  get diagnostics nk = row_count;
  return jsonb_build_object('sent', ns, 'failed', nf, 'retry', nr, 'skipped', nk);
end $$;

-- Kijkgegevens van één account in één maand, opgeteld over de profielen (titels en labels versleuteld; alleen de functie
-- newsletter ontsleutelt ze). [{kind, item_key, title, plays, minutes, episodes, first_at, last_at, first_label, last_label,
-- tmdb_id, poster, backdrop, approx}]
create or replace function public.bingr_recap_rows(p_user uuid, p_month text) returns jsonb
language sql stable security definer set search_path = public as $$
  with r as (select * from public.watch_month where user_id = p_user and month = p_month),
  ep as (select r.kind, r.item_key, count(distinct e) n from r, unnest(r.episodes) e group by 1, 2)
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from (
    select r.kind, r.item_key, (array_agg(r.title order by r.last_at desc) filter (where r.title is not null))[1] title,
      sum(r.plays)::int plays, round(sum(r.minutes), 1) minutes, coalesce(max(ep.n), 0)::int episodes,
      min(r.first_at) first_at, max(r.last_at) last_at,
      (array_agg(r.first_label order by r.first_at) filter (where r.first_label is not null))[1] first_label,
      (array_agg(r.last_label order by r.last_at desc) filter (where r.last_label is not null))[1] last_label,
      max(r.tmdb_id) tmdb_id, max(r.poster) poster, max(r.backdrop) backdrop, bool_or(r.approx) approx
    from r left join ep on ep.kind = r.kind and ep.item_key = r.item_key
    group by r.kind, r.item_key
    order by sum(r.minutes) desc
    limit 200
  ) x;
$$;

-- Testmail in het beheer: het account bij een adres (alleen id, taal en namen), of niets.
create or replace function public.bingr_recap_account(p_email text) returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object('id', u.id, 'lang', u.raw_user_meta_data->>'lang',
    'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), ''),
    'display_name', nullif(btrim(coalesce(u.raw_user_meta_data->>'display_name', u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name')), ''))
  from auth.users u where lower(u.email) = lower(btrim(p_email)) and u.deleted_at is null limit 1;
$$;

-- Geschiedenis voor het beheer: per maand alleen aantallen.
create or replace function public.bingr_recap_history(p_limit int default 13) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.month desc), '[]'::jsonb) from (
    select month, count(*) filter (where state = 'sent')::int sent, count(*) filter (where state = 'failed')::int failed,
      count(*) filter (where state = 'skipped')::int skipped, count(*) filter (where state in ('queued', 'sending'))::int open,
      min(claimed_at) first_at, max(done_at) last_at
    from public.recap_deliveries group by month order by month desc limit greatest(least(coalesce(p_limit, 13), 24), 1)
  ) x;
$$;

-- Opruimen (ook vanuit de cron van newsletter): wachtrij en aggregatie ouder dan 13 maanden.
create or replace function public.bingr_recap_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int; m int;
begin
  delete from public.recap_deliveries where month < public.bingr_watch_month_cutoff(now());
  get diagnostics n = row_count;
  delete from public.watch_month where month < public.bingr_watch_month_cutoff(now());
  get diagnostics m = row_count;
  return n + m;
end $$;
revoke all on function public.bingr_recap_candidates(text[], uuid, int) from public, anon, authenticated;
revoke all on function public.bingr_recap_claim(text, uuid[]) from public, anon, authenticated;
revoke all on function public.bingr_recap_mark(text, uuid[], uuid[], text[], uuid[], uuid[], uuid[]) from public, anon, authenticated;
revoke all on function public.bingr_recap_rows(uuid, text) from public, anon, authenticated;
revoke all on function public.bingr_recap_account(text) from public, anon, authenticated;
revoke all on function public.bingr_recap_history(int) from public, anon, authenticated;
revoke all on function public.bingr_recap_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_recap_candidates(text[], uuid, int) to service_role;
grant execute on function public.bingr_recap_claim(text, uuid[]) to service_role;
grant execute on function public.bingr_recap_mark(text, uuid[], uuid[], text[], uuid[], uuid[], uuid[]) to service_role;
grant execute on function public.bingr_recap_rows(uuid, text) to service_role;
grant execute on function public.bingr_recap_account(text) to service_role;
grant execute on function public.bingr_recap_history(int) to service_role;
grant execute on function public.bingr_recap_cleanup() to service_role;
-- <<< unittest recap

-- ---- Welkomstmail (functie newsletter, actie welcome_cron; docs/NEWSLETTER.md, sectie Welkomstmail) ----
-- Eén rij per account dat een welkomstmail kreeg (of krijgt): sent_at = verstuurd; error = korte foutcode (smtp_550, stuck)
-- of 'existing' (bij de eerste uitrol al bestaand lid: nooit een welkomstmail); een rij zonder sent_at en error = bezig.
-- Bij de EERSTE uitrol (tabel bestond nog niet) worden alle bevestigde accounts als 'existing' gemarkeerd, zodat alleen
-- nieuwe leden een welkomstmail krijgen. Daarna is dit blok een no-op.
do $$
begin
  if to_regclass('public.account_welcome') is null then
    create table public.account_welcome (
      user_id    uuid primary key references auth.users(id) on delete cascade,
      claimed_at timestamptz not null default now(),
      sent_at    timestamptz,
      error      text check (error is null or error ~ '^[a-z0-9_]{1,40}$')
    );
    insert into public.account_welcome (user_id, sent_at, error)
      select u.id, null, 'existing' from auth.users u where u.email_confirmed_at is not null
      on conflict (user_id) do nothing;
  end if;
end $$;
create index if not exists account_welcome_sent_idx on public.account_welcome (sent_at) where sent_at is not null;
alter table public.account_welcome enable row level security;
revoke all on public.account_welcome from anon, authenticated;

-- Volgende batch (max. 200, de functie vraagt 50) -> [{id, email, lang, first_name, newsletter}], meteen geclaimd met een rij.
-- Bevestigd in de laatste 7 dagen, niet verwijderd, niet geblokkeerd, nog geen rij. email_opt_out telt hier NIET (de
-- welkomstmail is transactioneel); `newsletter` = ingeschreven voor de nieuwsbrief (dan staat die alinea in de mail).
-- Een claim die 30 minuten blijft hangen wordt 'stuck' en niet opnieuw verstuurd (liever geen mail dan twee).
create or replace function public.bingr_welcome_take(p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare n int := greatest(least(coalesce(p_batch, 50), 200), 1); rows jsonb;
begin
  update public.account_welcome set error = 'stuck' where sent_at is null and error is null and claimed_at < now() - interval '30 minutes';
  with c as (
    select u.id from auth.users u
    where u.email is not null and u.email_confirmed_at is not null and u.email_confirmed_at > now() - interval '7 days'
      and u.deleted_at is null and (u.banned_until is null or u.banned_until <= now())
      and not exists (select 1 from public.account_welcome w where w.user_id = u.id)
    order by u.email_confirmed_at limit n),
  ins as (
    insert into public.account_welcome (user_id) select id from c on conflict (user_id) do nothing returning user_id)
  select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', u.raw_user_meta_data->>'lang',
    'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), ''),
    'newsletter', public.bingr_news_subscribed(u.id)) order by u.email_confirmed_at) into rows
  from auth.users u join ins on ins.user_id = u.id;
  return coalesce(rows, '[]'::jsonb);
end $$;
-- Resultaat: sent -> sent_at; failed -> error = code (niet opnieuw); retry (tijdelijke fout / niet aan toegekomen) -> rij weg,
-- de volgende ronde opnieuw (binnen de 7 dagen).
create or replace function public.bingr_welcome_mark(p_sent uuid[], p_failed uuid[], p_codes text[], p_retry uuid[])
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int; nr int;
begin
  update public.account_welcome set sent_at = now(), error = null
  where sent_at is null and user_id = any(coalesce(p_sent, '{}'));
  get diagnostics ns = row_count;
  update public.account_welcome w set error = case when f.code ~ '^[a-z0-9_]{1,40}$' then f.code else 'error' end
  from unnest(coalesce(p_failed, '{}'), coalesce(p_codes, '{}')) as f(id, code)
  where w.user_id = f.id and w.sent_at is null;
  get diagnostics nf = row_count;
  delete from public.account_welcome where sent_at is null and error is null and user_id = any(coalesce(p_retry, '{}'));
  get diagnostics nr = row_count;
  return jsonb_build_object('sent', ns, 'failed', nf, 'retry', nr);
end $$;
-- Aantallen voor het beheer: verstuurd in de laatste 7 dagen en wachtend (zou nu een welkomstmail krijgen).
create or replace function public.bingr_welcome_counts() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object(
    'sent_7d', (select count(*) from public.account_welcome w where w.sent_at > now() - interval '7 days'),
    'pending', (select count(*) from auth.users u
      where u.email is not null and u.email_confirmed_at is not null and u.email_confirmed_at > now() - interval '7 days'
        and u.deleted_at is null and (u.banned_until is null or u.banned_until <= now())
        and not exists (select 1 from public.account_welcome w where w.user_id = u.id)));
$$;
revoke all on function public.bingr_welcome_take(int) from public, anon, authenticated;
revoke all on function public.bingr_welcome_mark(uuid[], uuid[], text[], uuid[]) from public, anon, authenticated;
revoke all on function public.bingr_welcome_counts() from public, anon, authenticated;
grant execute on function public.bingr_welcome_take(int) to service_role;
grant execute on function public.bingr_welcome_mark(uuid[], uuid[], text[], uuid[]) to service_role;
grant execute on function public.bingr_welcome_counts() to service_role;

-- ---- Eigen mailing vanuit het beheer (functie newsletter, acties mailing_*; docs/NEWSLETTER.md, "Eigen mailing vanuit het beheer") ----
-- De beheerder stelt in bingr-beheer (tab Nieuwsbrief) een mail op in NL en EN en kiest de doelgroep:
--   newsletter = nieuwsbrief-abonnees (zelfde regels als bingr_news_subscribed: geen email_opt_out en geen newsletter_opt_out)
--   service    = servicebericht aan alle accounts met een bevestigd adres (ook na afmelden voor de nieuwsbrief of alle
--                berichten); alleen voor belangrijke service-informatie (voorwaarden, storingen), nooit reclame.
-- Altijd: bevestigd e-mailadres, niet verwijderd, niet (nu) geblokkeerd. Taal: user_metadata.lang leeg of nl* -> nl, anders en.
-- Bij het versturen wordt de lijst ontvangers één keer vastgelegd in mailing_recipients (primaire sleutel mailing + account:
-- iedereen hoogstens één mail per mailing). De functie newsletter verstuurt in batches (pg_cron bingr-mailing, elke 5
-- minuten, met een limiet per uur) en controleert vlak voor het versturen nog een keer de doelgroep. Geen adressen in
-- deze tabellen; het beheer ziet alleen onderwerpen en aantallen.
-- >>> unittest mailing
create table if not exists public.mailings (
  id               bigint generated always as identity primary key,
  request_id       uuid not null unique,
  created_at       timestamptz not null default now(),
  audience         text not null check (audience in ('newsletter', 'service')),
  content          jsonb not null,
  status           text not null default 'sending' check (status in ('sending', 'done', 'cancelled')),
  recipients       int not null default 0,
  recipients_nl    int not null default 0,
  recipients_en    int not null default 0,
  sent             int not null default 0,
  failed           int not null default 0,
  skipped          int not null default 0,
  cancelled        int not null default 0,
  finished_at      timestamptz,
  push_notified_at timestamptz
);
create index if not exists mailings_created_idx on public.mailings (created_at desc);
-- hoogstens één mailing tegelijk aan het versturen
create unique index if not exists mailings_one_active_idx on public.mailings ((true)) where status = 'sending';
alter table public.mailings enable row level security;
revoke all on public.mailings from anon, authenticated;

-- state: queued (wacht; ook na een tijdelijke SMTP-fout, max. 3 pogingen) -> sending (geclaimd) -> sent | failed |
-- skipped (intussen niet meer in de doelgroep) | cancelled (mailing geannuleerd). Een rij die 30 minuten op sending blijft
-- (functie gestopt tijdens het versturen) wordt failed en NIET opnieuw verstuurd (liever één mail te weinig dan dubbel).
create table if not exists public.mailing_recipients (
  mailing_id bigint not null references public.mailings(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  lang       text not null check (lang in ('nl', 'en')),
  state      text not null default 'queued' check (state in ('queued', 'sending', 'sent', 'failed', 'skipped', 'cancelled')),
  attempts   int not null default 0,
  claimed_at timestamptz,
  done_at    timestamptz,
  primary key (mailing_id, user_id)
);
create index if not exists mailing_recipients_open_idx on public.mailing_recipients (mailing_id, state) where state in ('queued', 'sending');
create index if not exists mailing_recipients_done_idx on public.mailing_recipients (done_at) where state in ('sent', 'failed');
alter table public.mailing_recipients enable row level security;
revoke all on public.mailing_recipients from anon, authenticated;

-- Doelgroep: (account, taal). Zelfde regels als eligible() in supabase/functions/newsletter/mailing.ts.
create or replace function public.bingr_mailing_audience(p_audience text) returns table (user_id uuid, lang text)
language sql stable security definer set search_path = public, auth as $$
  select u.id,
    case when coalesce(u.raw_user_meta_data->>'lang', '') = '' or lower(u.raw_user_meta_data->>'lang') like 'nl%' then 'nl' else 'en' end
  from auth.users u
  where p_audience in ('newsletter', 'service')
    and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null
    and (u.banned_until is null or u.banned_until <= now())
    and (p_audience = 'service' or not exists (select 1 from public.account_email_prefs p
      where p.user_id = u.id and (p.email_opt_out or p.newsletter_opt_out)));
$$;
-- Hoort één account (nog) bij de doelgroep? (vlak voor het versturen)
create or replace function public.bingr_mailing_eligible(p_user uuid, p_audience text) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select exists (select 1 from auth.users u
    where u.id = p_user and p_audience in ('newsletter', 'service')
      and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null
      and (u.banned_until is null or u.banned_until <= now())
      and (p_audience = 'service' or not exists (select 1 from public.account_email_prefs p
        where p.user_id = u.id and (p.email_opt_out or p.newsletter_opt_out))));
$$;
-- Aantallen per taal -> {nl, en, total}
create or replace function public.bingr_mailing_count(p_audience text) returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object('nl', count(*) filter (where a.lang = 'nl'), 'en', count(*) filter (where a.lang = 'en'), 'total', count(*))
  from public.bingr_mailing_audience(p_audience) a;
$$;

-- Mailing aanmaken en de ontvangers vastleggen -> {id, duplicate, recipients:{nl, en, total}} of {error}. Idempotent:
-- dezelfde request_id (uuid van het beheer per verzendopdracht) geeft de bestaande mailing terug in plaats van een tweede.
-- Fouten: bad_audience, no_recipients, mailing_busy (er wordt al een mailing verstuurd).
create or replace function public.bingr_mailing_create(p_request uuid, p_audience text, p_content jsonb) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare m record; mid bigint; nl int; en int;
begin
  if p_request is null then return jsonb_build_object('error', 'bad_request_id'); end if;
  if p_audience is null or p_audience not in ('newsletter', 'service') then return jsonb_build_object('error', 'bad_audience'); end if;
  if p_content is null or jsonb_typeof(p_content) <> 'object' then return jsonb_build_object('error', 'bad_content'); end if;
  select * into m from public.mailings where request_id = p_request;
  if found then
    return jsonb_build_object('id', m.id, 'duplicate', true,
      'recipients', jsonb_build_object('nl', m.recipients_nl, 'en', m.recipients_en, 'total', m.recipients));
  end if;
  if exists (select 1 from public.mailings where status = 'sending') then return jsonb_build_object('error', 'mailing_busy'); end if;
  select count(*) filter (where a.lang = 'nl'), count(*) filter (where a.lang = 'en') into nl, en
  from public.bingr_mailing_audience(p_audience) a;
  if nl + en = 0 then return jsonb_build_object('error', 'no_recipients'); end if;
  insert into public.mailings (request_id, audience, content) values (p_request, p_audience, p_content)
  on conflict do nothing returning id into mid;
  if mid is null then
    -- tegelijk aangemaakt: dezelfde opdracht (request_id) of een andere mailing is net begonnen
    select * into m from public.mailings where request_id = p_request;
    if found then
      return jsonb_build_object('id', m.id, 'duplicate', true,
        'recipients', jsonb_build_object('nl', m.recipients_nl, 'en', m.recipients_en, 'total', m.recipients));
    end if;
    return jsonb_build_object('error', 'mailing_busy');
  end if;
  insert into public.mailing_recipients (mailing_id, user_id, lang)
  select mid, a.user_id, a.lang from public.bingr_mailing_audience(p_audience) a
  on conflict (mailing_id, user_id) do nothing;
  select count(*) filter (where r.lang = 'nl'), count(*) filter (where r.lang = 'en') into nl, en
  from public.mailing_recipients r where r.mailing_id = mid;
  update public.mailings set recipients = nl + en, recipients_nl = nl, recipients_en = en where id = mid;
  return jsonb_build_object('id', mid, 'duplicate', false, 'recipients', jsonb_build_object('nl', nl, 'en', en, 'total', nl + en));
end $$;

-- Volgende batch -> {items:[{id, email, lang, first_name}], done, busy}. Claimt 'queued'-rijen (state 'sending', poging + 1);
-- wie intussen niet meer bij de doelgroep hoort (afgemeld, geblokkeerd, verwijderd) wordt 'skipped'. Niets meer open:
-- de mailing is klaar (status done, finished_at).
create or replace function public.bingr_mailing_take(p_mailing bigint, p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare m record; n int := greatest(least(coalesce(p_batch, 50), 200), 1); ids uuid[]; f int; s int; rows jsonb;
begin
  select * into m from public.mailings where id = p_mailing for update;
  if not found or m.status <> 'sending' then return jsonb_build_object('items', '[]'::jsonb, 'done', true, 'busy', false); end if;
  update public.mailing_recipients set state = 'failed', done_at = now()
  where mailing_id = p_mailing and state = 'sending' and claimed_at < now() - interval '30 minutes';
  get diagnostics f = row_count;
  with c as (
    select r.user_id from public.mailing_recipients r where r.mailing_id = p_mailing and r.state = 'queued'
    order by r.user_id limit n for update skip locked),
  u as (
    update public.mailing_recipients r set state = 'sending', claimed_at = now(), attempts = r.attempts + 1 from c
    where r.mailing_id = p_mailing and r.user_id = c.user_id returning r.user_id)
  select coalesce(array_agg(u.user_id), '{}') into ids from u;
  update public.mailing_recipients r set state = 'skipped', done_at = now()
  where r.mailing_id = p_mailing and r.user_id = any(ids) and r.state = 'sending'
    and not public.bingr_mailing_eligible(r.user_id, m.audience);
  get diagnostics s = row_count;
  if f + s > 0 then update public.mailings set failed = failed + f, skipped = skipped + s where id = p_mailing; end if;
  select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', r.lang,
    'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), '')) order by u.id) into rows
  from public.mailing_recipients r join auth.users u on u.id = r.user_id
  where r.mailing_id = p_mailing and r.user_id = any(ids) and r.state = 'sending';
  if rows is not null then return jsonb_build_object('items', rows, 'done', false, 'busy', false); end if;
  if exists (select 1 from public.mailing_recipients where mailing_id = p_mailing and state = 'sending') then
    return jsonb_build_object('items', '[]'::jsonb, 'done', false, 'busy', true);
  end if;
  if exists (select 1 from public.mailing_recipients where mailing_id = p_mailing and state = 'queued') then
    return jsonb_build_object('items', '[]'::jsonb, 'done', false, 'busy', false);
  end if;
  update public.mailings set status = 'done', finished_at = now() where id = p_mailing and status = 'sending';
  return jsonb_build_object('items', '[]'::jsonb, 'done', true, 'busy', false);
end $$;

-- Resultaat van een batch: sent / failed / retry (tijdelijke fout: terug naar queued, na 3 pogingen failed) / release
-- (niet aan toegekomen: terug naar queued zonder dat het als poging telt). Alleen rijen die op 'sending' staan.
create or replace function public.bingr_mailing_mark(p_mailing bigint, p_sent uuid[], p_failed uuid[], p_retry uuid[], p_release uuid[] default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int; nr int;
begin
  update public.mailing_recipients set state = 'queued', attempts = greatest(attempts - 1, 0)
  where mailing_id = p_mailing and state = 'sending' and user_id = any(coalesce(p_release, '{}'));
  update public.mailing_recipients set state = 'sent', done_at = now()
  where mailing_id = p_mailing and state = 'sending' and user_id = any(coalesce(p_sent, '{}'));
  get diagnostics ns = row_count;
  update public.mailing_recipients set state = 'failed', done_at = now()
  where mailing_id = p_mailing and state = 'sending' and (user_id = any(coalesce(p_failed, '{}'))
    or (user_id = any(coalesce(p_retry, '{}')) and attempts >= 3));
  get diagnostics nf = row_count;
  update public.mailing_recipients set state = 'queued'
  where mailing_id = p_mailing and state = 'sending' and user_id = any(coalesce(p_retry, '{}'));
  get diagnostics nr = row_count;
  update public.mailings set sent = sent + ns, failed = failed + nf where id = p_mailing;
  -- geannuleerd terwijl deze batch liep: wat nu weer 'queued' staat gaat ook niet meer
  update public.mailing_recipients r set state = 'cancelled', done_at = now()
  from public.mailings m where m.id = p_mailing and m.status = 'cancelled' and r.mailing_id = p_mailing and r.state = 'queued';
  get diagnostics nr = row_count;
  if nr > 0 then update public.mailings set cancelled = cancelled + nr where id = p_mailing; end if;
  return jsonb_build_object('sent', ns, 'failed', nf);
end $$;

-- Annuleren zolang de mailing nog niet klaar is: wat nog in de wachtrij staat gaat niet meer; een batch die nu loopt
-- maakt zijn mails af. -> {ok, cancelled} | {ok:false, error:'not_active'}
create or replace function public.bingr_mailing_cancel(p_mailing bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update public.mailings set status = 'cancelled', finished_at = now() where id = p_mailing and status = 'sending';
  if not found then return jsonb_build_object('ok', false, 'error', 'not_active'); end if;
  update public.mailing_recipients set state = 'cancelled', done_at = now() where mailing_id = p_mailing and state = 'queued';
  get diagnostics n = row_count;
  update public.mailings set cancelled = cancelled + n where id = p_mailing;
  return jsonb_build_object('ok', true, 'cancelled', n);
end $$;

-- Mails (verstuurd of mislukt) van alle mailings in het laatste uur: voor de limiet per uur.
create or replace function public.bingr_mailing_sent_last_hour() returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.mailing_recipients where state in ('sent', 'failed') and done_at > now() - interval '1 hour';
$$;
-- Open rijen (queued of sending) van een mailing: "te gaan" in het beheer.
create or replace function public.bingr_mailing_open(p_mailing bigint) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.mailing_recipients where mailing_id = p_mailing and state in ('queued', 'sending');
$$;
-- Opruimen: ontvangerslijsten van mailings die langer dan 90 dagen klaar zijn (de tellers in mailings blijven).
create or replace function public.bingr_mailing_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.mailing_recipients r using public.mailings m
  where r.mailing_id = m.id and m.status <> 'sending' and m.finished_at < now() - interval '90 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.bingr_mailing_audience(text) from public, anon, authenticated;
revoke all on function public.bingr_mailing_eligible(uuid, text) from public, anon, authenticated;
revoke all on function public.bingr_mailing_count(text) from public, anon, authenticated;
revoke all on function public.bingr_mailing_create(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.bingr_mailing_take(bigint, int) from public, anon, authenticated;
revoke all on function public.bingr_mailing_mark(bigint, uuid[], uuid[], uuid[], uuid[]) from public, anon, authenticated;
revoke all on function public.bingr_mailing_cancel(bigint) from public, anon, authenticated;
revoke all on function public.bingr_mailing_sent_last_hour() from public, anon, authenticated;
revoke all on function public.bingr_mailing_open(bigint) from public, anon, authenticated;
revoke all on function public.bingr_mailing_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_mailing_audience(text) to service_role;
grant execute on function public.bingr_mailing_eligible(uuid, text) to service_role;
grant execute on function public.bingr_mailing_count(text) to service_role;
grant execute on function public.bingr_mailing_create(uuid, text, jsonb) to service_role;
grant execute on function public.bingr_mailing_take(bigint, int) to service_role;
grant execute on function public.bingr_mailing_mark(bigint, uuid[], uuid[], uuid[], uuid[]) to service_role;
grant execute on function public.bingr_mailing_cancel(bigint) to service_role;
grant execute on function public.bingr_mailing_sent_last_hour() to service_role;
grant execute on function public.bingr_mailing_open(bigint) to service_role;
grant execute on function public.bingr_mailing_cleanup() to service_role;
grant select, insert, update, delete on public.mailings, public.mailing_recipients to service_role;
-- <<< unittest mailing

-- ============================================================================================================
-- Insights in het beheer (tab Overzicht van bingr-beheer, functie admin, actie insights): aantallen per tijdvak voor de
-- grafieken. De functie admin rekent de grenzen van de tijdvakken uit (Europe/Amsterdam, per 5 min / uur / dag / maand) en
-- stuurt ze als oplopende lijst p_edges (n+1 momenten = n tijdvakken). Terug komt per serie een lijst van n aantallen, of
-- null als de serie hier niet te tellen is. Nooit gegevens per persoon: alleen tellingen per tijdvak.
-- Hulpje (niet aan te roepen van buiten): telt de rijen (at, w) van een vaste query uit bingr_admin_insights per tijdvak;
-- in die query is $1 = p_edges, $2 = begin, $3 = einde.
-- >>> unittest insights-bin
create or replace function public.bingr_insights_bin(p_edges timestamptz[], p_sql text) returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare n int := array_length(p_edges, 1) - 1; res jsonb;
begin
  execute format(
    'select coalesce(jsonb_agg(coalesce(c.v, 0) order by g.i), ''[]''::jsonb)
       from generate_series(1, %s) g(i)
       left join (select width_bucket(s.at, $1) i, sum(s.w)::bigint v from (%s) s(at, w)
                   where s.at >= $2 and s.at < $3 group by 1) c on c.i = g.i', n, p_sql)
    into res using p_edges, p_edges[1], p_edges[n + 1];
  return res;
end $$;
revoke all on function public.bingr_insights_bin(timestamptz[], text) from public, anon, authenticated, service_role;
-- <<< unittest insights-bin

-- p_metric: accounts (new_users; active_users alleen met p_daily) | signins | streams (live, movie, episode) |
-- push (sent, failed) | purchases (paid, refunded; build 133) | support (new, closed). p_daily = tijdvakken van een dag of langer (gegevens per dag tellen mee).
create or replace function public.bingr_admin_insights(p_metric text, p_edges timestamptz[], p_daily boolean default false)
returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare n int := coalesce(array_length(p_edges, 1), 0) - 1; k text; kinds text[];
        res jsonb := '{}'::jsonb; q text;
begin
  if n < 1 or n > 1000 or array_position(p_edges, null) is not null then return null; end if;
  if exists (select 1 from generate_series(1, n) i where p_edges[i] >= p_edges[i + 1]) then return null; end if;
  if p_metric = 'accounts' then
    res := jsonb_build_object('new_users', public.bingr_insights_bin(p_edges,
      'select created_at, 1 from auth.users where created_at >= $2 and created_at < $3'));
    -- account_logins: één rij per account per UTC-dag; telt op 12:00 UTC van die dag
    if p_daily then
      res := res || jsonb_build_object('active_users', public.bingr_insights_bin(p_edges,
        'select (day + time ''12:00'') at time zone ''UTC'', 1 from public.account_logins
          where day between ($2 at time zone ''UTC'')::date - 1 and ($3 at time zone ''UTC'')::date'));
    end if;
  elsif p_metric = 'signins' then
    if to_regclass('auth.audit_log_entries') is not null then
      begin
        res := jsonb_build_object('signins', public.bingr_insights_bin(p_edges,
          'select created_at, 1 from auth.audit_log_entries
            where created_at >= $2 and created_at < $3 and payload->>''action'' = ''login'''));
      exception when others then res := '{}'::jsonb;
      end;
    end if;
  elsif p_metric = 'streams' then
    foreach k in array array['live', 'movie', 'episode'] loop
      kinds := case k when 'live' then array['live', 'catchup', 'channel'] when 'movie' then array['movie', 'vod']
                      else array['episode', 'series'] end;
      if p_daily then
        -- account_watch_stats: per lokale dag (Europe/Amsterdam of de tijdzone van de app), 400 dagen bewaard
        q := format('select (day + time ''12:00'') at time zone ''Europe/Amsterdam'', plays from public.account_watch_stats
                      where kind = %L and day between ($2 at time zone ''Europe/Amsterdam'')::date - 1
                                                  and ($3 at time zone ''Europe/Amsterdam'')::date', k);
      else
        -- per uur of 5 minuten: gestarte streams uit account_watch_log (8 dagen bewaard)
        q := format('select started_at, 1 from public.account_watch_log
                      where started_at >= $2 and started_at < $3 and lower(coalesce(kind, '''')) = any(%L::text[])', kinds);
      end if;
      res := res || jsonb_build_object(k, public.bingr_insights_bin(p_edges, q));
    end loop;
  elsif p_metric = 'push' then
    -- push_deliveries: per apparaat, 30 dagen bewaard; daarvoor de tellers per bericht (push_messages.counts)
    res := jsonb_build_object(
      'sent', public.bingr_insights_bin(p_edges,
        'select sent_at, 1 from public.push_deliveries
          where state = ''sent'' and sent_at >= greatest($2, now() - interval ''30 days'') and sent_at < $3
         union all
         select created_at, coalesce((counts->>''sent'')::int, 0) from public.push_messages
          where created_at >= $2 and created_at < least($3, now() - interval ''30 days'')'),
      'failed', public.bingr_insights_bin(p_edges,
        'select coalesce(claimed_at, created_at), 1 from public.push_deliveries
          where state in (''failed'', ''invalid'') and coalesce(claimed_at, created_at) >= greatest($2, now() - interval ''30 days'')
            and coalesce(claimed_at, created_at) < $3
         union all
         select created_at, coalesce((counts->>''failed'')::int, 0) + coalesce((counts->>''invalid'')::int, 0) from public.push_messages
          where created_at >= $2 and created_at < least($3, now() - interval ''30 days'')'));
  elsif p_metric = 'purchases' then
    -- build 133: betaalde aankopen (op het moment van betalen) en terugbetalingen/chargebacks (op dat moment)
    res := jsonb_build_object(
      'paid', public.bingr_insights_bin(p_edges,
        'select paid_at, 1 from public.billing_purchases where paid_at >= $2 and paid_at < $3'),
      'refunded', public.bingr_insights_bin(p_edges,
        'select refunded_at, 1 from public.billing_purchases where refunded_at >= $2 and refunded_at < $3'));
  elsif p_metric = 'support' then
    res := jsonb_build_object(
      'new', public.bingr_insights_bin(p_edges,
        'select created_at, 1 from public.support_tickets where created_at >= $2 and created_at < $3'),
      'closed', public.bingr_insights_bin(p_edges,
        'select closed_at, 1 from public.support_tickets where status = ''closed'' and closed_at >= $2 and closed_at < $3'));
  else
    return null;
  end if;
  return res;
end $$;
revoke all on function public.bingr_admin_insights(text, timestamptz[], boolean) from public, anon, authenticated;
grant execute on function public.bingr_admin_insights(text, timestamptz[], boolean) to service_role;
create index if not exists support_tickets_closed_idx on public.support_tickets (closed_at) where closed_at is not null;
create index if not exists push_deliveries_sent_idx on public.push_deliveries (sent_at) where sent_at is not null;
create index if not exists push_messages_created_idx on public.push_messages (created_at);
-- Storingen (monitors van de statuspagina) en gepland onderhoud in een periode, als banden op de tijdas van de grafieken
-- in het beheer. Alleen naam en tijden (zoals op de openbare statuspagina): geen oorzaak, doel of andere gegevens.
create or replace function public.bingr_admin_insights_events(p_from timestamptz, p_to timestamptz) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(e order by e->>'from'), '[]'::jsonb) from (
    select jsonb_build_object('kind', 'incident', 'name', m.name_nl, 'from', i.started_at, 'to', i.ended_at) e
      from public.status_incidents i join public.status_monitors m on m.id = i.monitor_id
     where m.public and m.kind <> 'devices' and i.started_at < p_to and coalesce(i.ended_at, now()) > p_from
    union all
    select jsonb_build_object('kind', 'maintenance', 'name', n.title_nl, 'from', coalesce(n.window_start, n.started_at),
                              'to', coalesce(n.window_end, n.resolved_at))
      from public.status_notices n
     where n.kind = 'maintenance' and n.status not in ('cancelled', 'scheduled')
       and coalesce(n.window_start, n.started_at) < p_to and coalesce(n.window_end, n.resolved_at, now()) > p_from
    order by 1 limit 40) x(e);
$$;
revoke all on function public.bingr_admin_insights_events(timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function public.bingr_admin_insights_events(timestamptz, timestamptz) to service_role;

-- ============================================================================================================
-- build 134: bescherming tegen nepaccounts (docs/ACCOUNT.md, "Bescherming tegen nepaccounts (build 134)"). Zonder captcha
-- en zonder app-update: Supabase Auth roept bij elk nieuw account (POST /auth/v1/signup, ook vanaf tv-apps en de website)
-- de Postgres-hook bingr_before_user_created aan (Before User Created; aangezet door de Backend-workflow). Die weigert:
--   rate_limit  meer dan signup_limits.per_hour (3) nieuwe accounts per uur of per_day (10) per 24 uur vanaf één netwerk
--               (IPv4-adres of IPv6-/64), 429;
--   name        een voor- of achternaam met een link, e-mailadres of HTML (zelfde regel als de trigger bingr_user_names), 400;
--   disposable  een wegwerp-e-mailadres (tabel disposable_domains, ook subdomeinen), 400;
--   honeypot    (build 138) user_metadata.hp niet leeg: het verborgen veld "website" van de webformulieren is ingevuld, 400;
--   too_fast    (build 138) user_metadata.fill_ms aanwezig en < 1500: formulier sneller verstuurd dan een mens kan, 400.
--               Beide met de neutrale melding "Something went wrong. Please try again." (geen hint voor bots). De apps sturen
--               hp en fill_ms niet mee: ontbreken = toestaan. De trigger bingr_user_names haalt hp en fill_ms weer uit de
--               opgeslagen metadata (nooit zichtbaar in het beheer of in mails).
-- Nooit een IP-adres of e-mailadres opgeslagen: alleen sha256(geheime salt | netwerk) in signup_attempts, 7 dagen bewaard.
-- Accounts die het beheer of de CI via de admin-API maakt, roepen de hook niet aan (Supabase Auth); zonder IP-adres of met
-- een andere provider dan e-mail laat de hook alles door. Bij een fout in de hook zelf: toestaan (nooit legitieme
-- aanmeldingen blokkeren door een storing). Onbevestigde accounts verdwijnen na 48 uur (bingr_signup_cleanup, elk uur).
-- Het blok tussen de unittest-markeringen wordt ook los getest met Postgres (supabase/tests/signup_guard_test.sh).
-- >>> unittest signup-guard

create table if not exists public.signup_attempts (
  id      bigint generated always as identity primary key,
  ip_hash text not null check (ip_hash ~ '^[0-9a-f]{64}$'),
  at      timestamptz not null default now(),
  allowed boolean not null,
  reason  text check (reason is null or reason in ('rate_limit', 'disposable', 'name', 'honeypot', 'too_fast'))
);
-- build 138: redenen honeypot en too_fast erbij (bestaande tabel: de check opnieuw zetten als hij ze nog niet kent)
do $$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.signup_attempts'::regclass and contype = 'c'
                 and pg_get_constraintdef(oid) like '%too_fast%') then
    alter table public.signup_attempts drop constraint if exists signup_attempts_reason_check;
    alter table public.signup_attempts add constraint signup_attempts_reason_check
      check (reason is null or reason in ('rate_limit', 'disposable', 'name', 'honeypot', 'too_fast'));
  end if;
end $$;
create index if not exists signup_attempts_ip_idx on public.signup_attempts (ip_hash, at) where allowed;
create index if not exists signup_attempts_at_idx on public.signup_attempts (at);
alter table public.signup_attempts enable row level security;
revoke all on public.signup_attempts from anon, authenticated;

-- Geheime salt voor de IP-hash: één keer in de database gemaakt (nooit in de repo of een log), alleen voor de functies hier.
create table if not exists public.signup_guard_secret (
  id   int primary key default 1 check (id = 1),
  salt text not null check (char_length(salt) >= 32)
);
alter table public.signup_guard_secret enable row level security;
revoke all on public.signup_guard_secret from anon, authenticated, service_role;
insert into public.signup_guard_secret (id, salt)
values (1, encode(sha256(convert_to(gen_random_uuid()::text || gen_random_uuid()::text || clock_timestamp()::text, 'UTF8')), 'hex'))
on conflict (id) do nothing;

-- Wegwerpdomeinen: source 'list' = github.com/disposable-email-domains/disposable-email-domains (de workflow vult en ververst
-- ze, vast op een commit), 'own' = eigen aanvulling hieronder (blijft ook staan als de lijst niet te laden is).
create table if not exists public.disposable_domains (
  domain   text primary key check (char_length(domain) <= 253 and domain ~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'),
  source   text not null default 'own' check (source in ('list', 'own')),
  added_at timestamptz not null default now()
);
alter table public.disposable_domains enable row level security;
revoke all on public.disposable_domains from anon, authenticated;
insert into public.disposable_domains (domain, source) values
  ('mailinator.com', 'own'), ('yopmail.com', 'own'), ('guerrillamail.com', 'own'), ('sharklasers.com', 'own'),
  ('10minutemail.com', 'own'), ('temp-mail.org', 'own'), ('tempmail.com', 'own'), ('trashmail.com', 'own'),
  ('getnada.com', 'own'), ('maildrop.cc', 'own'), ('dispostable.com', 'own'), ('mohmal.com', 'own'),
  ('emailondeck.com', 'own'), ('throwawaymail.com', 'own'), ('mintemail.com', 'own'), ('fakeinbox.com', 'own')
on conflict (domain) do update set source = 'own';

-- Onbevestigde accounts die automatisch verwijderd zijn: alleen het aantal per ronde (voor het beheer), 400 dagen bewaard.
create table if not exists public.signup_cleanups (
  id      bigint generated always as identity primary key,
  at      timestamptz not null default now(),
  deleted int not null check (deleted >= 0)
);
alter table public.signup_cleanups enable row level security;
revoke all on public.signup_cleanups from anon, authenticated;

-- Limieten (aan te passen zonder deploy): nieuwe accounts per netwerk per uur en per 24 uur. Bestaande waarden blijven staan.
insert into public.app_settings (key, value) values ('signup_limits', '{"per_hour": 3, "per_day": 10}'::jsonb)
on conflict (key) do nothing;
-- build 137: bevestigen per e-mail verplicht (true) of tijdelijk uit (false; de workflow Backend zet dan mailer_autoconfirm aan
-- en bevestigt vastzittende accounts). Alleen weer op true als de e-2-e-test (job authmail) de bevestigingsmail bewijst.
insert into public.app_settings (key, value) values ('require_email_confirm', 'false'::jsonb)
on conflict (key) do nothing;

-- Netwerk van een IP-adres: IPv4 zoals het is (ook ::ffff:a.b.c.d), IPv6 per /64 (één aansluiting); onleesbaar = de tekst.
create or replace function public.bingr_signup_ip_key(p_ip text) returns text
language plpgsql immutable set search_path = public as $$
declare a inet; s text := lower(btrim(coalesce(p_ip, '')));
begin
  if s ~ '^::ffff:\d+\.\d+\.\d+\.\d+$' then s := substr(s, 8); end if;
  begin
    a := s::inet;
  exception when others then
    return left(s, 100);
  end;
  if family(a) = 6 then return host(network(set_masklen(a, 64))) || '/64'; end if;
  return host(a);
end $$;
create or replace function public.bingr_signup_ip_hash(p_ip text) returns text
language sql stable security definer set search_path = public as $$
  select encode(sha256(convert_to(s.salt || '|' || public.bingr_signup_ip_key(p_ip), 'UTF8')), 'hex')
  from public.signup_guard_secret s where s.id = 1
$$;

-- Wegwerpadres? Het domein of een bovenliggend domein (a.b.mailinator.com -> mailinator.com) staat in disposable_domains.
create or replace function public.bingr_email_disposable(p_email text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare d text; parts text[]; n int; cands text[] := '{}';
begin
  d := rtrim(lower(btrim(coalesce(substring(coalesce(p_email, '') from '@([^@]*)$'), ''))), '.');
  if d = '' then return false; end if;
  parts := string_to_array(d, '.');
  n := coalesce(array_length(parts, 1), 0);
  for i in 1 .. n - 1 loop
    cands := cands || array_to_string(parts[i:n], '.');
  end loop;
  return exists (select 1 from public.disposable_domains where domain = any (cands));
end $$;

-- De hook (Supabase Auth, Before User Created). event = {metadata:{ip_address,…}, user:{email, app_metadata, user_metadata,…}}.
-- Terug: '{}' = toestaan; {"error":{"http_code":4xx,"message":…}} = weigeren (Auth geeft die status en msg door; error_code
-- is dan "unknown"). De apps tonen bij een onbekende fout "Something went wrong. Please try again."; de website (koppelen)
-- herkent "Too many" als te veel pogingen. Daarom korte, neutrale Engelse teksten.
create or replace function public.bingr_before_user_created(event jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  u jsonb := case when jsonb_typeof(event->'user') = 'object' then event->'user' else '{}'::jsonb end;
  ip text := nullif(btrim(coalesce(event->'metadata'->>'ip_address', '')), '');
  prov text := coalesce(nullif(u->'app_metadata'->>'provider', ''), 'email');
  meta jsonb := u->'user_metadata';
  lim jsonb; per_hour int := 3; per_day int := 10; h text; reason text; fill numeric;
begin
  -- geen gewone aanmelding (admin-API zonder IP, anoniem of een andere provider): toestaan
  if ip is null or prov <> 'email' or coalesce(u->>'is_anonymous', 'false') = 'true' then return '{}'::jsonb; end if;
  begin
    h := public.bingr_signup_ip_hash(ip);
    if h is null then return '{}'::jsonb; end if;
    select value into lim from public.app_settings where key = 'signup_limits';
    if jsonb_typeof(lim->'per_hour') = 'number' then per_hour := least(greatest((lim->>'per_hour')::numeric::int, 1), 10000); end if;
    if jsonb_typeof(lim->'per_day') = 'number' then per_day := least(greatest((lim->>'per_day')::numeric::int, 1), 10000); end if;
    -- gelijktijdige aanmeldingen vanaf hetzelfde netwerk na elkaar tellen
    perform pg_advisory_xact_lock(hashtextextended('bingr_signup:' || h, 0));
    -- build 138: honeypot en tijdmeting van de webformulieren (de apps sturen ze niet: ontbreken = toestaan)
    if jsonb_typeof(meta) = 'object' then
      if jsonb_typeof(meta->'fill_ms') = 'number' then fill := (meta->>'fill_ms')::numeric;
      elsif jsonb_typeof(meta->'fill_ms') = 'string' and btrim(meta->>'fill_ms') ~ '^-?[0-9]{1,15}(\.[0-9]+)?$' then fill := btrim(meta->>'fill_ms')::numeric;
      end if;
    end if;
    if jsonb_typeof(meta) = 'object' and jsonb_typeof(meta->'hp') is not null and jsonb_typeof(meta->'hp') <> 'null'
       and not (jsonb_typeof(meta->'hp') = 'string' and btrim(meta->>'hp') = '') then
      reason := 'honeypot';
    elsif fill is not null and fill < 1500 then
      reason := 'too_fast';
    elsif (select count(*) from public.signup_attempts where ip_hash = h and allowed and at > now() - interval '1 hour') >= per_hour
       or (select count(*) from public.signup_attempts where ip_hash = h and allowed and at > now() - interval '24 hours') >= per_day then
      reason := 'rate_limit';
    elsif jsonb_typeof(meta) = 'object' and exists (
        select 1 from unnest(array['first_name', 'last_name']) k
        where jsonb_typeof(meta->k) is not null and jsonb_typeof(meta->k) <> 'null'
          and (jsonb_typeof(meta->k) <> 'string' or public.bingr_person_name_invalid(meta->>k))) then
      reason := 'name';
    elsif public.bingr_email_disposable(u->>'email') then
      reason := 'disposable';
    end if;
    insert into public.signup_attempts (ip_hash, allowed, reason) values (h, reason is null, reason);
  exception when others then
    raise warning 'bingr_before_user_created: % (%)', sqlerrm, sqlstate;
    return '{}'::jsonb;
  end;
  if reason = 'rate_limit' then
    return jsonb_build_object('error', jsonb_build_object('http_code', 429, 'message', 'Too many sign-ups from this network. Try again later.'));
  elsif reason = 'name' then
    return jsonb_build_object('error', jsonb_build_object('http_code', 400, 'message', 'Names cannot contain links, email addresses or HTML.'));
  elsif reason = 'disposable' then
    return jsonb_build_object('error', jsonb_build_object('http_code', 400, 'message', 'Use a permanent email address. Disposable email addresses are not accepted.'));
  elsif reason in ('honeypot', 'too_fast') then
    return jsonb_build_object('error', jsonb_build_object('http_code', 400, 'message', 'Something went wrong. Please try again.'));
  end if;
  return '{}'::jsonb;
end $$;

-- Opruimen (pg_cron bingr-unconfirmed-cleanup, elk uur): onbevestigde accounts ouder dan 48 uur verwijderen, alleen als er
-- niets aan hangt (geen abonnement, aankoop, blokkade, supportticket, profielen of apparaten; nooit ingelogd, niet
-- uitgenodigd). Max. 500 per ronde. Alleen het aantal wordt bewaard (signup_cleanups). p_only = alleen dat account (CI-test;
-- telt niet mee). Terug: {deleted}.
create or replace function public.bingr_signup_cleanup(p_only uuid default null) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare n int := 0;
begin
  delete from auth.users u where u.id in (
    select x.id from auth.users x
    where x.email_confirmed_at is null and x.phone_confirmed_at is null and x.created_at < now() - interval '48 hours'
      and x.last_sign_in_at is null and x.invited_at is null and x.email is not null
      and (p_only is null or x.id = p_only)
      and not exists (select 1 from public.account_plans p where p.user_id = x.id)
      and not exists (select 1 from public.billing_purchases b where b.user_id = x.id)
      and not exists (select 1 from public.account_blocks k where k.user_id = x.id)
      and not exists (select 1 from public.support_tickets t where t.user_id = x.id)
      and not exists (select 1 from public.account_data d where d.user_id = x.id)
      and not exists (select 1 from public.account_devices v where v.user_id = x.id)
    order by x.created_at limit 500);
  get diagnostics n = row_count;
  if p_only is null and n > 0 then insert into public.signup_cleanups (deleted) values (n); end if;
  return jsonb_build_object('deleted', n);
end $$;

-- Pogingen na 7 dagen weg, tellingen van het opruimen na 400 dagen (dagelijks via bingr_support_cleanup).
create or replace function public.bingr_signup_attempts_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.signup_attempts where at < now() - interval '7 days';
  get diagnostics n = row_count;
  delete from public.signup_cleanups where at < now() - interval '400 days';
  return n;
end $$;

-- Beheer (functie admin, Overzicht): alleen aantallen. Geweigerd per reden (24 uur / 7 dagen), toegestaan, verwijderde
-- onbevestigde accounts en het aantal wegwerpdomeinen. Redenen: rate_limit, disposable, name, honeypot, too_fast (build 138).
create or replace function public.bingr_admin_signup_guard() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'rejected_24h', (select jsonb_build_object('total', count(*), 'rate_limit', count(*) filter (where reason = 'rate_limit'),
        'disposable', count(*) filter (where reason = 'disposable'), 'name', count(*) filter (where reason = 'name'),
        'honeypot', count(*) filter (where reason = 'honeypot'), 'too_fast', count(*) filter (where reason = 'too_fast'))
      from public.signup_attempts where not allowed and at > now() - interval '24 hours'),
    'rejected_7d', (select jsonb_build_object('total', count(*), 'rate_limit', count(*) filter (where reason = 'rate_limit'),
        'disposable', count(*) filter (where reason = 'disposable'), 'name', count(*) filter (where reason = 'name'),
        'honeypot', count(*) filter (where reason = 'honeypot'), 'too_fast', count(*) filter (where reason = 'too_fast'))
      from public.signup_attempts where not allowed and at > now() - interval '7 days'),
    'allowed_24h', (select count(*) from public.signup_attempts where allowed and at > now() - interval '24 hours'),
    'allowed_7d', (select count(*) from public.signup_attempts where allowed and at > now() - interval '7 days'),
    'unconfirmed_deleted_24h', (select coalesce(sum(deleted), 0) from public.signup_cleanups where at > now() - interval '24 hours'),
    'unconfirmed_deleted_7d', (select coalesce(sum(deleted), 0) from public.signup_cleanups where at > now() - interval '7 days'),
    'disposable_domains', (select count(*) from public.disposable_domains))
$$;

revoke all on function public.bingr_signup_ip_key(text) from public, anon, authenticated, service_role;
revoke all on function public.bingr_signup_ip_hash(text) from public, anon, authenticated, service_role;
revoke all on function public.bingr_email_disposable(text) from public, anon, authenticated, service_role;
revoke all on function public.bingr_before_user_created(jsonb) from public, anon, authenticated, service_role;
revoke all on function public.bingr_signup_cleanup(uuid) from public, anon, authenticated, service_role;
revoke all on function public.bingr_signup_attempts_cleanup() from public, anon, authenticated, service_role;
revoke all on function public.bingr_admin_signup_guard() from public, anon, authenticated;
grant execute on function public.bingr_admin_signup_guard() to service_role;
grant usage on schema public to supabase_auth_admin;
grant execute on function public.bingr_before_user_created(jsonb) to supabase_auth_admin;
-- <<< unittest signup-guard

-- ============================================================================================================
-- Inlogbescherming per account (Supabase Auth, hook Password Verification Attempt; aangezet door de Backend-workflow,
-- docs/ACCOUNT.md "Inlogbescherming"). Auth roept de hook aan bij elke wachtwoordcontrole van een bestaand account
-- (inloggen met e-mail + wachtwoord, ook de controle bij delete_account) met event = {user_id, valid}.
-- 5 foute wachtwoorden binnen 15 minuten = dat account 15 minuten dicht (ook met het goede wachtwoord); elke volgende
-- blokkade binnen 24 uur duurt twee keer zo lang (15 -> 30 -> 60 minuten, max. 60). Gelukt = teller weg. Bestaande sessies
-- blijven werken (verversen gaat niet langs de hook). Terug: {"decision":"continue"} of
-- {"error":{"http_code":429,"message":"Too many attempts. Try again in 15 minutes."}} (kort, neutraal, Engels; de apps en
-- de website tonen bij 429 hun eigen tekst "te veel pogingen"). Alleen user_id en tijden, geen IP's of wachtwoorden;
-- rijen na 1 dag weg (in de hook en in bingr_cleanup). Een fout in de hook houdt niemand tegen (continue + warning).
-- Het blok tussen de unittest-markeringen wordt ook los getest met Postgres (supabase/tests/password_guard_test.sh).
-- >>> unittest password-guard
create table if not exists public.auth_password_failures (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  failures     int not null default 0,
  window_start timestamptz not null default now(),
  locked_until timestamptz,
  lock_level   int not null default 0,
  updated_at   timestamptz not null default now()
);
create index if not exists auth_password_failures_updated_idx on public.auth_password_failures (updated_at);
alter table public.auth_password_failures enable row level security;
revoke all on public.auth_password_failures from public, anon, authenticated;

create or replace function public.bingr_password_lock_message(p_until timestamptz) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('error', jsonb_build_object('http_code', 429, 'message',
    'Too many attempts. Try again in ' || m || case when m = 1 then ' minute.' else ' minutes.' end))
  from (select greatest(1, ceil(extract(epoch from p_until - now()) / 60))::int as m) x
$$;

create or replace function public.bingr_password_attempt(event jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid; ok boolean; have boolean; r public.auth_password_failures%rowtype; lvl int; until_ts timestamptz;
  max_fail constant int := 5; win constant interval := interval '15 minutes';
begin
  begin
    uid := nullif(event->>'user_id', '')::uuid;
    ok := coalesce((event->>'valid')::boolean, false);
  exception when others then
    return jsonb_build_object('decision', 'continue');
  end;
  if uid is null then return jsonb_build_object('decision', 'continue'); end if;
  begin
    select * into r from public.auth_password_failures where user_id = uid for update;
    have := found;
    if have and r.updated_at < now() - interval '1 day' and (r.locked_until is null or r.locked_until < now()) then
      delete from public.auth_password_failures where user_id = uid;
      have := false;
    end if;
    -- dicht: ook een goed wachtwoord wordt geweigerd
    if have and r.locked_until is not null and r.locked_until > now() then
      return public.bingr_password_lock_message(r.locked_until);
    end if;
    if ok then
      if have then delete from public.auth_password_failures where user_id = uid; end if;
      return jsonb_build_object('decision', 'continue');
    end if;
    if not have then
      insert into public.auth_password_failures (user_id, failures, window_start, updated_at) values (uid, 1, now(), now())
      on conflict (user_id) do update set failures = public.auth_password_failures.failures + 1, updated_at = now();
      return jsonb_build_object('decision', 'continue');
    end if;
    if r.window_start < now() - win then r.failures := 0; r.window_start := now(); end if;
    r.failures := r.failures + 1;
    if r.failures >= max_fail then
      lvl := least(coalesce(r.lock_level, 0) + 1, 3);
      until_ts := now() + win * power(2, lvl - 1)::int;
      update public.auth_password_failures set failures = 0, window_start = now(), locked_until = until_ts,
        lock_level = lvl, updated_at = now() where user_id = uid;
      return public.bingr_password_lock_message(until_ts);
    end if;
    update public.auth_password_failures set failures = r.failures, window_start = r.window_start, updated_at = now()
    where user_id = uid;
    return jsonb_build_object('decision', 'continue');
  exception when others then
    raise warning 'bingr_password_attempt: % (%)', sqlerrm, sqlstate;
    return jsonb_build_object('decision', 'continue');
  end;
end $$;

-- opruimen: rijen zonder lopende blokkade na 1 dag weg (ook via bingr_cleanup)
create or replace function public.bingr_password_failures_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.auth_password_failures where updated_at < now() - interval '1 day' and (locked_until is null or locked_until < now());
  get diagnostics n = row_count;
  return n;
end $$;

revoke all on function public.bingr_password_lock_message(timestamptz) from public, anon, authenticated, service_role;
revoke all on function public.bingr_password_attempt(jsonb) from public, anon, authenticated, service_role;
revoke all on function public.bingr_password_failures_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_password_failures_cleanup() to service_role;
grant usage on schema public to supabase_auth_admin;
grant execute on function public.bingr_password_attempt(jsonb) to supabase_auth_admin;
-- <<< unittest password-guard

-- ============================================================================================================
-- build 141: inloggen via de Edge Function login (docs/ACCOUNT.md "Inloggen via de functie login (build 141)").
-- De hook Password Verification Attempt (hierboven) kan op het Free-plan niet aan. Daarom loopt inloggen met e-mail en
-- wachtwoord via de functie login: die telt per IP en per e-mail (alleen gezouten hashes), houdt de blokkade per account
-- bij in auth_password_failures (dezelfde regels via bingr_password_attempt: 5 fouten in 15 min = 15 min dicht, oplopend
-- 30/60) en laat het wachtwoord daarna door GoTrue zelf controleren (met Sb-Forwarded-For = het IP van de bezoeker).
-- De directe route /auth/v1/token?grant_type=password gaat dicht met de Custom Access Token hook (Free-plan):
-- bingr_access_token_hook eist bij authentication_method 'password' een vers login-ticket (enkel gebruik, < 60 s) dat de
-- functie login (of device-auth bij delete_account) net heeft gezet. Schakelaar app_settings.login_via_function_required
-- (standaard false = de hook laat alles door); testmodus per account: app_metadata.bingr_login_ticket_required = true.
-- Alleen user_id, hashes en tijden; geen e-mailadressen, IP's of wachtwoorden. Een fout in de hook houdt niemand tegen.
-- Het blok tussen de unittest-markeringen wordt ook los getest (supabase/tests/login_function_test.sh).
-- >>> unittest login-function
insert into public.app_settings (key, value) values ('login_via_function_required', 'false'::jsonb)
on conflict (key) do nothing;

-- Geheime salt voor de hashes van IP en e-mail in rate_limits (één keer in de database gemaakt, nooit in de repo of een log)
create table if not exists public.login_guard_secret (
  id   int primary key default 1 check (id = 1),
  salt text not null check (char_length(salt) >= 32)
);
alter table public.login_guard_secret enable row level security;
revoke all on public.login_guard_secret from public, anon, authenticated, service_role;
insert into public.login_guard_secret (id, salt)
values (1, encode(sha256(convert_to(gen_random_uuid()::text || gen_random_uuid()::text || clock_timestamp()::text, 'UTF8')), 'hex'))
on conflict (id) do nothing;

-- Login-tickets: de functie login zet er één vlak voor de wachtwoordcontrole door GoTrue; de hook verbruikt hem.
create table if not exists public.login_tickets (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists login_tickets_user_idx on public.login_tickets (user_id, created_at);
create index if not exists login_tickets_created_idx on public.login_tickets (created_at);
alter table public.login_tickets enable row level security;
revoke all on public.login_tickets from public, anon, authenticated;

-- seconden tot het einde van het lopende venster van bingr_rate_hit (zelfde indeling in buckets)
create or replace function public.bingr_login_window_left(p_window int) returns int
language sql stable set search_path = '' as $$
  select greatest(1, (p_window - (floor(extract(epoch from now()))::bigint % p_window))::int)
$$;

-- Begin van een inlogpoging (alleen service_role, functie login). Terug:
--   {"status":"rate","retry_after":s}    te veel pogingen vanaf dit IP of voor dit e-mailadres
--   {"status":"locked","retry_after":s}  account dicht (auth_password_failures)
--   {"status":"continue","user_id":…}    door naar GoTrue; er staat een vers ticket (user_id ontbreekt = onbekend adres)
create or replace function public.bingr_login_begin(p_email text, p_ip text, p_ip_max int default 30, p_ip_window int default 600,
  p_email_max int default 10, p_email_window int default 900) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e text := lower(btrim(coalesce(p_email, ''))); s text; uid uuid; lu timestamptz;
begin
  select salt into s from public.login_guard_secret where id = 1;
  if not public.bingr_rate_hit('login:ip:' || encode(sha256(convert_to(s || '|ip|' || coalesce(p_ip, '?'), 'UTF8')), 'hex'), p_ip_max, p_ip_window) then
    return jsonb_build_object('status', 'rate', 'retry_after', public.bingr_login_window_left(p_ip_window));
  end if;
  if not public.bingr_rate_hit('login:e:' || encode(sha256(convert_to(s || '|e|' || e, 'UTF8')), 'hex'), p_email_max, p_email_window) then
    return jsonb_build_object('status', 'rate', 'retry_after', public.bingr_login_window_left(p_email_window));
  end if;
  -- verlopen tickets van iedereen weg (klein en geïndexeerd)
  delete from public.login_tickets where created_at < now() - interval '5 minutes';
  select u.id into uid from auth.users u where u.email = e limit 1;
  if uid is null then return jsonb_build_object('status', 'continue'); end if;
  select f.locked_until into lu from public.auth_password_failures f where f.user_id = uid;
  if lu is not null and lu > now() then
    return jsonb_build_object('status', 'locked', 'retry_after', greatest(1, ceil(extract(epoch from lu - now()))::int));
  end if;
  insert into public.login_tickets (user_id) values (uid);
  return jsonb_build_object('status', 'continue', 'user_id', uid);
end $$;

-- Ticket los zetten zonder tellen (device-auth: wachtwoordcontrole bij delete_account). Terug: false = account dicht.
create or replace function public.bingr_login_ticket(p_user uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.auth_password_failures where user_id = p_user and locked_until > now()) then return false; end if;
  delete from public.login_tickets where user_id = p_user and created_at < now() - interval '60 seconds';
  insert into public.login_tickets (user_id) values (p_user);
  return true;
end $$;

-- Einde van een inlogpoging (alleen service_role). p_result: 'ok' (teller weg), 'wrong' (fout wachtwoord: tellen via
-- bingr_password_attempt, zelfde regels als de hook), anders alleen het ticket weg. Openstaande tickets gaan altijd weg.
-- Terug: {"status":"ok"} of {"status":"locked","retry_after":s} (deze fout gaf de blokkade).
create or replace function public.bingr_login_finish(p_user uuid, p_result text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; lu timestamptz;
begin
  delete from public.login_tickets where user_id = p_user;
  if p_user is null or p_result not in ('ok', 'wrong') then return jsonb_build_object('status', 'ok'); end if;
  r := public.bingr_password_attempt(jsonb_build_object('user_id', p_user, 'valid', p_result = 'ok'));
  if r ? 'error' then
    select locked_until into lu from public.auth_password_failures where user_id = p_user;
    return jsonb_build_object('status', 'locked', 'retry_after', greatest(1, ceil(extract(epoch from coalesce(lu, now() + interval '15 minutes') - now()))::int));
  end if;
  return jsonb_build_object('status', 'ok');
end $$;

-- Custom Access Token hook (Supabase Auth, ook op het Free-plan; aangezet door Backend). Laat de claims ongewijzigd.
-- Alleen bij authentication_method 'password' en met de schakelaar aan (of de testmodus van dat account): een ticket van
-- < 60 s verbruiken, anders weigeren (403). Verversen, links/OTP, herstel, uitnodiging en admin gaan nooit langs de eis.
create or replace function public.bingr_access_token_hook(event jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid; req boolean := false; tid bigint;
begin
  if coalesce(event->>'authentication_method', '') <> 'password' then
    return jsonb_build_object('claims', event->'claims');
  end if;
  begin
    uid := nullif(event->>'user_id', '')::uuid;
    select coalesce((value #>> '{}')::boolean, false) into req from public.app_settings where key = 'login_via_function_required';
    req := coalesce(req, false) or coalesce((event #>> '{claims,app_metadata,bingr_login_ticket_required}')::boolean, false);
    if not req or uid is null then return jsonb_build_object('claims', event->'claims'); end if;
    select id into tid from public.login_tickets
    where user_id = uid and created_at > now() - interval '60 seconds'
    order by created_at limit 1 for update skip locked;
    if tid is null then
      return jsonb_build_object('error', jsonb_build_object('http_code', 403,
        'message', 'Sign in with the latest version of Bingr.'));
    end if;
    delete from public.login_tickets where id = tid;
    return jsonb_build_object('claims', event->'claims');
  exception when others then
    raise warning 'bingr_access_token_hook: % (%)', sqlerrm, sqlstate;
    return jsonb_build_object('claims', event->'claims');
  end;
end $$;

revoke all on function public.bingr_login_window_left(int) from public, anon, authenticated;
revoke all on function public.bingr_login_begin(text, text, int, int, int, int) from public, anon, authenticated;
revoke all on function public.bingr_login_ticket(uuid) from public, anon, authenticated;
revoke all on function public.bingr_login_finish(uuid, text) from public, anon, authenticated;
revoke all on function public.bingr_access_token_hook(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.bingr_login_begin(text, text, int, int, int, int) to service_role;
grant execute on function public.bingr_login_ticket(uuid) to service_role;
grant execute on function public.bingr_login_finish(uuid, text) to service_role;
grant usage on schema public to supabase_auth_admin;
grant execute on function public.bingr_access_token_hook(jsonb) to supabase_auth_admin;
-- <<< unittest login-function

-- ============================================================================================================
-- Beheer (bingr-beheer, functie admin): Kijkt nu, tab Server, landen en Windows. Alleen voor het beheer: geen changelog.
-- Alles hier is alleen voor de service role (de functie admin en device-auth); nooit voor anon of authenticated.

-- 1. Platformgroep van een apparaat (account_devices.platform is wat de app stuurt: "iPhone", "iPad", "Mac", "Apple TV",
--    "Android", "Android tablet", "Android TV", "Google TV", "Fire TV", "tizen", "browser", sinds de Windows-app "windows").
--    Zelfde regels als platformFromDevice in _shared/plans.ts, plus windows. Onbekend = 'other'.
create or replace function public.bingr_platform_group(p text) returns text
language sql immutable set search_path = public as $$
  select case
    when s ~ '^(apple ?tv|tvos)$' then 'tvos'
    when s ~ '^(iphone|ios)$' then 'ios'
    when s ~ '^(ipad|ipados)$' then 'ipados'
    when s ~ '^(mac|macos|mac catalyst)$' then 'macos'
    when s ~ '^(tizen|samsung tv)$' then 'tizen'
    when s ~ '^(webos|lg ?tv|lg ?webos)$' then 'webos'
    when s ~ '^(windows|win32|win64)$' then 'windows'
    when s ~ '^(browser|web)$' then 'web'
    when s ~ '(android ?tv|google ?tv|fire ?tv|androidtv)' then 'androidtv'
    when s ~ '^android' then 'android'
    else 'other' end
  from (select lower(btrim(coalesce(p, ''))) s) x;
$$;
revoke all on function public.bingr_platform_group(text) from public, anon, authenticated;
grant execute on function public.bingr_platform_group(text) to service_role;

-- 2. Land per account (laatst gezien) en per apparaat. Alleen de landcode (ISO 3166-1 alpha-2); nooit het IP-adres.
--    device-auth bepaalt hem in de functie zelf uit het IP-adres van de aanvraag met de eigen land-IP-tabel (bucket geoip,
--    _shared/geoip.ts; cf-ipcountry komt niet tot in de functie) en zet hem bij register_device en heartbeat (_shared/country.ts). Hoogstens één schrijfactie per uur per account als het land gelijk
--    blijft. Gaat mee bij het verwijderen van het account (on delete cascade).
create table if not exists public.account_country (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  country    text not null check (country ~ '^[A-Z]{2}$'),
  updated_at timestamptz not null default now()
);
create index if not exists account_country_cc_idx on public.account_country (country);
alter table public.account_country enable row level security;
revoke all on public.account_country from anon, authenticated;
alter table public.account_devices add column if not exists country text;

create or replace function public.bingr_set_country(p_user uuid, p_device text, p_country text) returns void
language plpgsql security definer set search_path = public as $$
declare cc text := upper(btrim(coalesce(p_country, '')));
begin
  -- XX = onbekend, T1 = Tor (Cloudflare); alleen echte landcodes
  if p_user is null or cc !~ '^[A-Z]{2}$' or cc in ('XX', 'T1') then return; end if;
  insert into public.account_country as c (user_id, country) values (p_user, cc)
  on conflict (user_id) do update set country = excluded.country, updated_at = now()
    where c.country <> excluded.country or c.updated_at < now() - interval '1 hour';
  if coalesce(p_device, '') <> '' then
    update public.account_devices set country = cc where user_id = p_user and device_id = p_device and country is distinct from cc;
  end if;
exception when foreign_key_violation then
  return; -- account net verwijderd
end $$;
revoke all on function public.bingr_set_country(uuid, text, text) from public, anon, authenticated;
grant execute on function public.bingr_set_country(uuid, text, text) to service_role;

-- Verdeling per land voor het overzicht: accounts (laatst gezien land) en hoeveel daarvan actief in 30 dagen.
create or replace function public.bingr_admin_countries() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object(
    'accounts', (select count(*) from auth.users),
    'known', (select count(*) from public.account_country c join auth.users u on u.id = c.user_id),
    'items', coalesce((select jsonb_agg(jsonb_build_object('country', x.country, 'accounts', x.n, 'active_30d', x.a) order by x.n desc, x.country)
      from (select c.country, count(*) n,
                   count(*) filter (where exists (select 1 from public.account_logins l where l.user_id = c.user_id
                                                  and l.day > (now() at time zone 'utc')::date - 30)) a
              from public.account_country c join auth.users u on u.id = c.user_id group by c.country) x), '[]'::jsonb));
$$;
revoke all on function public.bingr_admin_countries() from public, anon, authenticated;
grant execute on function public.bingr_admin_countries() to service_role;

-- Filter van de gebruikerslijst, nu ook op land: 'country:NL' (laatst gezien land) of 'country:?' (nog onbekend).
-- Zelfde als hierboven voor de andere filters (deze definitie vervangt die van bovenaan dit bestand).
create or replace function public.bingr_admin_user_match(p_user uuid, p_filter text) returns boolean
language plpgsql stable security definer set search_path = public, auth as $$
declare f text := coalesce(p_filter, '');
begin
  if f like 'country:%' then
    if f = 'country:?' then return not exists (select 1 from public.account_country c where c.user_id = p_user); end if;
    return exists (select 1 from public.account_country c where c.user_id = p_user and c.country = substr(f, 9, 2));
  end if;
  return case f
    when 'blocked' then exists (select 1 from public.account_blocks b where b.user_id = p_user and b.lifted_at is null)
    when 'lifetime' then exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
    when 'free' then not exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
    when 'custom' then exists (select 1 from public.account_plans p where p.user_id = p_user and (p.max_streams is not null or p.max_devices is not null))
    -- build 193: toegang uit de Apple-sandbox (gemerkte Lifetime of testabonnement die nu geldt)
    when 'sandbox' then exists (select 1 from public.account_plans p where p.user_id = p_user and p.sandbox and p.plan = 'lifetime'
                                 and (p.source is distinct from 'purchase' or p.premium_until is null or p.premium_until > now()))
    else true end;
end $$;
revoke all on function public.bingr_admin_user_match(uuid, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_user_match(uuid, text) to service_role;

-- Build 194: filter op wat een account precies heeft: 'access:<code>' (zie bingr_admin_access), of 'access:subscription'
-- voor elk lopend Premium-abonnement (maand, halfjaar of jaar). Zelfde als hierboven; deze definitie vervangt de vorige.
create or replace function public.bingr_admin_user_match(p_user uuid, p_filter text) returns boolean
language plpgsql stable security definer set search_path = public, auth as $$
declare f text := coalesce(p_filter, ''); a text;
begin
  if f like 'access:%' then
    a := public.bingr_admin_access(p_user) ->> 'access';
    if f = 'access:subscription' then return a in ('monthly', 'half_year', 'yearly', 'subscription'); end if;
    return a = substr(f, 8);
  end if;
  if f like 'country:%' then
    if f = 'country:?' then return not exists (select 1 from public.account_country c where c.user_id = p_user); end if;
    return exists (select 1 from public.account_country c where c.user_id = p_user and c.country = substr(f, 9, 2));
  end if;
  return case f
    when 'blocked' then exists (select 1 from public.account_blocks b where b.user_id = p_user and b.lifted_at is null)
    when 'lifetime' then exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
    when 'free' then not exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
    when 'custom' then exists (select 1 from public.account_plans p where p.user_id = p_user and (p.max_streams is not null or p.max_devices is not null))
    when 'sandbox' then exists (select 1 from public.account_plans p where p.user_id = p_user and p.sandbox and p.plan = 'lifetime'
                                 and (p.source is distinct from 'purchase' or p.premium_until is null or p.premium_until > now()))
    else true end;
end $$;
revoke all on function public.bingr_admin_user_match(uuid, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_user_match(uuid, text) to service_role;

-- 3. Kijkt nu (tegel op het overzicht): wie kijkt er nu, met account, profiel, apparaat, platform, titel en soort.
--    Zelfde grens als stats.watching_now (ping in de laatste 90 s). Titels en profielnamen kunnen versleuteld zijn
--    (`enc1:…`, build 146); de functie admin ontsleutelt ze in het geheugen en maskeert het e-mailadres. Max. 500 rijen.
create or replace function public.bingr_admin_streams_now() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', s.user_id, 'email', u.email,
      'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), ''), 'last_name', nullif(btrim(u.raw_user_meta_data->>'last_name'), ''),
      'plan', coalesce(p.plan, 'free'), 'country', c.country,
      'device_name', d.name, 'platform', d.platform, 'platform_group', public.bingr_platform_group(d.platform),
      'app_version', d.app_version, 'device_country', d.country,
      'profile_name', s.profile_name, 'title', s.title, 'series_title', s.series_title, 'kind', s.kind,
      'started_at', s.started_at, 'last_ping', s.last_ping) order by s.started_at desc), '[]'::jsonb)
  from (select * from public.account_streams where last_ping > now() - interval '90 seconds' order by started_at desc limit 500) s
  join auth.users u on u.id = s.user_id
  left join public.account_devices d on d.user_id = s.user_id and d.device_id = s.device_id
  left join public.account_plans p on p.user_id = s.user_id
  left join public.account_country c on c.user_id = s.user_id;
$$;
revoke all on function public.bingr_admin_streams_now() from public, anon, authenticated;
grant execute on function public.bingr_admin_streams_now() to service_role;

-- 4. Tab Server: actuele stand (bingr_admin_server_now) en één rij per dag (admin_server_daily, UTC) voor de grafieken.
--    Alleen aantallen en groottes; geen gegevens per persoon. pg_cron: bingr-server-sample (elke 5 min: piek van
--    gelijktijdige streams) en bingr-server-snapshot (elk uur: de rij van vandaag bijwerken). 800 dagen bewaard.
create table if not exists public.admin_server_daily (
  day        date primary key,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.admin_server_daily enable row level security;
revoke all on public.admin_server_daily from anon, authenticated;

-- schatting van het aantal rijen (statistieken van Postgres, geen count(*) op grote tabellen); null = bestaat niet
create or replace function public.bingr_rel_rows(p_rel text) returns bigint
language sql stable security definer set search_path = public as $$
  select case when c.reltuples < 0 then null else c.reltuples::bigint end
  from pg_class c where c.oid = to_regclass(p_rel);
$$;
revoke all on function public.bingr_rel_rows(text) from public, anon, authenticated;

-- Grootte van de opslag per bucket (storage.objects.metadata.size), alleen aantallen en bytes.
create or replace function public.bingr_storage_usage() returns jsonb
language plpgsql stable security definer set search_path = public, storage as $$
declare r jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('bucket', b.id, 'public', b.public, 'objects', coalesce(o.n, 0), 'bytes', coalesce(o.bytes, 0)) order by b.id), '[]'::jsonb)
  into r from storage.buckets b
  left join (select bucket_id, count(*) n, sum(coalesce((metadata->>'size')::bigint, 0)) bytes from storage.objects group by 1) o on o.bucket_id = b.id;
  return r;
exception when others then
  return '[]'::jsonb;
end $$;
revoke all on function public.bingr_storage_usage() from public, anon, authenticated;

-- Cron-jobs (pg_cron): naam, schema, aan/uit, laatste uitvoering en fouten in 24 uur. Geen commando's (daar kan een
-- geheim in staan) en geen foutmeldingen (kunnen servergegevens bevatten). Zonder pg_cron: [].
create or replace function public.bingr_cron_jobs() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object('name', j.jobname, 'schedule', j.schedule, 'active', j.active,
        'last_start', l.start_time, 'last_end', l.end_time, 'last_status', l.status,
        'runs_24h', coalesce(s.runs, 0), 'failed_24h', coalesce(s.failed, 0)) order by j.jobname), '[]'::jsonb)
    from cron.job j
    left join lateral (select d.start_time, d.end_time, d.status from cron.job_run_details d where d.jobid = j.jobid
                       order by d.start_time desc limit 1) l on true
    left join lateral (select count(*) runs, count(*) filter (where d.status = 'failed') failed from cron.job_run_details d
                       where d.jobid = j.jobid and d.start_time > now() - interval '24 hours') s on true $q$ into r;
  return r;
exception when others then
  return '[]'::jsonb;
end $$;
revoke all on function public.bingr_cron_jobs() from public, anon, authenticated;

-- Tellers van één UTC-dag (voor admin_server_daily). Groottes en totalen zijn de stand op het moment van meten.
create or replace function public.bingr_server_metrics(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare a timestamptz := p_day::timestamptz at time zone 'utc'; b timestamptz := (p_day + 1)::timestamptz at time zone 'utc';
  st jsonb := public.bingr_storage_usage(); res jsonb;
begin
  res := jsonb_build_object(
    'db_bytes', pg_database_size(current_database()),
    'storage_bytes', (select coalesce(sum((e->>'bytes')::bigint), 0) from jsonb_array_elements(st) e),
    'storage_objects', (select coalesce(sum((e->>'objects')::bigint), 0) from jsonb_array_elements(st) e),
    'accounts', (select count(*) from auth.users),
    'new_users', (select count(*) from auth.users where created_at >= a and created_at < b),
    'active_users', (select count(*) from public.account_logins where day = p_day),
    'devices', (select count(*) from public.account_devices),
    'devices_active', (select jsonb_object_agg(g, n) from (select public.bingr_platform_group(platform) g, count(*) n
                         from public.account_devices where last_seen_at > b - interval '30 days' and created_at < b group by 1) x),
    'streams_started', (select count(*) from public.account_watch_log where started_at >= a and started_at < b),
    'signins', coalesce((select n from public.bingr_audit_logins(2) where day = p_day), 0),
    'login_failures', (select coalesce(sum(failures), 0) from public.auth_password_failures where updated_at >= a and updated_at < b),
    'login_locks', (select count(*) from public.auth_password_failures where locked_until is not null and updated_at >= a and updated_at < b),
    'blocked', (select count(distinct user_id) from public.account_blocks where lifted_at is null),
    'proxy_requests', (select coalesce(sum(requests), 0) from public.proxy_usage where bucket >= a and bucket < b),
    'proxy_bytes', (select coalesce(sum(bytes), 0) from public.proxy_usage where bucket >= a and bucket < b),
    'push_sent', (select count(*) from public.push_deliveries where state = 'sent' and sent_at >= a and sent_at < b),
    'push_failed', (select count(*) from public.push_deliveries where state in ('failed', 'invalid') and created_at >= a and created_at < b),
    'mail_sent', (select count(*) from public.newsletter_deliveries where state = 'sent' and done_at >= a and done_at < b)
               + (select count(*) from public.mailing_recipients where state = 'sent' and done_at >= a and done_at < b),
    'mail_failed', (select count(*) from public.newsletter_deliveries where state = 'failed' and done_at >= a and done_at < b)
               + (select count(*) from public.mailing_recipients where state = 'failed' and done_at >= a and done_at < b),
    'rows', jsonb_build_object(
      'account_watch_log', public.bingr_rel_rows('public.account_watch_log'), 'account_watch_stats', public.bingr_rel_rows('public.account_watch_stats'),
      'admin_audit', public.bingr_rel_rows('public.admin_audit'), 'status_checks', public.bingr_rel_rows('public.status_checks'),
      'push_deliveries', public.bingr_rel_rows('public.push_deliveries'), 'support_messages', public.bingr_rel_rows('public.support_messages'),
      'rate_limits', public.bingr_rel_rows('public.rate_limits'), 'proxy_usage', public.bingr_rel_rows('public.proxy_usage'))
  );
  return res;
end $$;
revoke all on function public.bingr_server_metrics(date) from public, anon, authenticated;

-- Elke 5 minuten: gelijktijdige streams nu; piek van vandaag (en per uur) in admin_server_daily.
create or replace function public.bingr_admin_server_sample() returns void
language plpgsql security definer set search_path = public as $$
declare n int; d date := (now() at time zone 'utc')::date; h text := extract(hour from now() at time zone 'utc')::int::text;
begin
  select count(*) into n from public.account_streams where last_ping > now() - interval '90 seconds';
  insert into public.admin_server_daily as x (day, data) values (d, jsonb_build_object('streams_peak', n, 'peak_h', jsonb_build_object(h, n)))
  on conflict (day) do update set
    data = x.data || jsonb_build_object(
      'streams_peak', greatest(coalesce((x.data->>'streams_peak')::int, 0), n),
      'peak_h', coalesce(x.data->'peak_h', '{}'::jsonb) || jsonb_build_object(h, greatest(coalesce((x.data->'peak_h'->>h)::int, 0), n))),
    updated_at = now();
end $$;
revoke all on function public.bingr_admin_server_sample() from public, anon, authenticated;
grant execute on function public.bingr_admin_server_sample() to service_role;

-- Elk uur: de rij van vandaag bijwerken (en kort na middernacht die van gisteren afmaken). De piek en de gegevens van
-- de Edge Functions (fn, gezet door de workflow Serverstatistieken) blijven staan.
create or replace function public.bingr_admin_server_snapshot() returns void
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'utc')::date; dd date;
begin
  foreach dd in array case when extract(hour from now() at time zone 'utc') < 1 then array[d - 1, d] else array[d] end loop
    insert into public.admin_server_daily as x (day, data) values (dd, public.bingr_server_metrics(dd))
    on conflict (day) do update set data = x.data || public.bingr_server_metrics(dd), updated_at = now();
  end loop;
  delete from public.admin_server_daily where admin_server_daily.day < d - 800;
end $$;
revoke all on function public.bingr_admin_server_snapshot() from public, anon, authenticated;
grant execute on function public.bingr_admin_server_snapshot() to service_role;

-- Actuele stand voor de tab Server (de functie admin): groottes, tabellen, opslag, cron, wachtrijen en tellers van vandaag.
create or replace function public.bingr_admin_server_now() returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare d date := (now() at time zone 'utc')::date;
begin
  return jsonb_build_object(
    'at', now(), 'day', d,
    'today', public.bingr_server_metrics(d) || coalesce((select jsonb_build_object('streams_peak', x.data->'streams_peak', 'peak_h', x.data->'peak_h', 'fn', x.data->'fn')
                                                         from public.admin_server_daily x where x.day = d), '{}'::jsonb),
    'db', jsonb_build_object('bytes', pg_database_size(current_database()), 'version', current_setting('server_version_num')::int,
                             'connections', (select count(*) from pg_stat_activity where datname = current_database())),
    'tables', coalesce((select jsonb_agg(jsonb_build_object('name', t.name, 'bytes', t.bytes, 'rows', t.rows) order by t.bytes desc) from (
        select n.nspname || '.' || c.relname as name, pg_total_relation_size(c.oid) as bytes,
               case when c.reltuples < 0 then null else c.reltuples::bigint end as rows
          from pg_class c join pg_namespace n on n.oid = c.relnamespace
         where c.relkind in ('r', 'p') and n.nspname in ('public', 'auth', 'storage', 'cron', 'net')
         order by pg_total_relation_size(c.oid) desc limit 20) t), '[]'::jsonb),
    'counts', jsonb_build_object(
      'accounts', (select count(*) from auth.users), 'confirmed', (select count(*) from auth.users where email_confirmed_at is not null),
      'active_7d', (select count(distinct user_id) from public.account_logins where day > d - 7),
      'active_30d', (select count(distinct user_id) from public.account_logins where day > d - 30),
      'devices', (select count(*) from public.account_devices),
      'streams_now', (select count(*) from public.account_streams where last_ping > now() - interval '90 seconds'),
      'support_tickets', (select count(*) from public.support_tickets), 'push_devices', (select count(*) from public.push_devices),
      'blocked', (select count(distinct user_id) from public.account_blocks where lifted_at is null),
      'locked_now', (select count(*) from public.auth_password_failures where locked_until > now())),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('platform', g, 'devices', n, 'active_30d', a, 'live', l) order by n desc) from (
        select public.bingr_platform_group(platform) g, count(*) n,
               count(*) filter (where last_seen_at > now() - interval '30 days') a,
               count(*) filter (where last_seen_at > now() - interval '15 minutes') l
          from public.account_devices group by 1) x), '[]'::jsonb),
    'storage', public.bingr_storage_usage(),
    'cron', public.bingr_cron_jobs(),
    'queues', jsonb_build_object(
      'push', (select count(*) from public.push_deliveries where state in ('queued', 'sending')),
      'newsletter', (select count(*) from public.newsletter_deliveries where state in ('queued', 'sending')),
      'mailing', (select count(*) from public.mailing_recipients where state in ('queued', 'sending')),
      'status_mail', (select count(*) from public.status_mail_queue where done_at is null and not cancelled)),
    'proxy_30d', (select jsonb_build_object('requests', coalesce(sum(requests), 0), 'bytes', coalesce(sum(bytes), 0), 'accounts', count(distinct user_id))
                    from public.proxy_usage where bucket > now() - interval '30 days'),
    'first_day', (select min(day) from public.admin_server_daily)
  );
end $$;
revoke all on function public.bingr_admin_server_now() from public, anon, authenticated;
grant execute on function public.bingr_admin_server_now() to service_role;

-- Dagrijen voor de grafieken (p_from t/m p_to, hoogstens 800 dagen).
create or replace function public.bingr_admin_server_days(p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('day', day, 'data', data) order by day), '[]'::jsonb)
  from public.admin_server_daily where day >= p_from and day <= p_to and day > p_to - 800;
$$;
revoke all on function public.bingr_admin_server_days(date, date) from public, anon, authenticated;
grant execute on function public.bingr_admin_server_days(date, date) to service_role;

-- Gegevens van de Edge Functions per dag (alleen de workflow Serverstatistieken, met de Management API in GitHub-secrets):
-- p_fn = {"device-auth": {"calls": n, "errors": n, "avg_ms": n, "p95_ms": n}, …}. Overschrijft alleen data.fn van die dag.
create or replace function public.bingr_admin_server_fn(p_day date, p_fn jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_day is null or jsonb_typeof(p_fn) is distinct from 'object' then return; end if;
  insert into public.admin_server_daily as x (day, data) values (p_day, jsonb_build_object('fn', p_fn))
  on conflict (day) do update set data = x.data || jsonb_build_object('fn', p_fn), updated_at = now();
end $$;
revoke all on function public.bingr_admin_server_fn(date, jsonb) from public, anon, authenticated;
grant execute on function public.bingr_admin_server_fn(date, jsonb) to service_role;

-- Planning (pg_cron, zonder geheim: alleen SQL in de database). cron.schedule met dezelfde naam werkt de taak bij.
do $$ begin
  perform cron.schedule('bingr-server-sample', '*/5 * * * *', $cmd$ select public.bingr_admin_server_sample(); $cmd$);
  perform cron.schedule('bingr-server-snapshot', '41 * * * *', $cmd$ select public.bingr_admin_server_snapshot(); $cmd$);
exception when others then
  raise notice 'pg_cron niet beschikbaar (tab Server zonder dagrijen): %', sqlerrm;
end $$;
do $$ begin
  -- meteen een rij voor vandaag (anders pas na het eerste uur)
  if not exists (select 1 from public.admin_server_daily where day = (now() at time zone 'utc')::date) then
    perform public.bingr_admin_server_snapshot();
  end if;
end $$;

-- 5. Windows op de statuspagina (groep Apps): de GitHub-build van bingr-windows (zoals Apple) en de openbare download
--    (bingr.online/windows -> dl.php?app=windows). De monitor Windows-download (id exe, soort head) staat niet meer in de
--    standaardlijst en is uit (zie onderaan); de download zelf werkt gewoon.
insert into public.status_monitors (id, name_nl, name_en, grp, kind, target, keyword, interval_min, public, enabled, builtin, sort) values
  ('windows',  'Windows',            'Windows',          'apps', 'gh_workflow', 'LRvdLinden/bingr-windows|build.yml|main',        null, 15, true, true, true, 40)
on conflict (id) do nothing;

-- build 235 (AVG): eenmalige tokens voor acties die per mail bevestigd worden (account verwijderen voor accounts zonder wachtwoord).
-- Alleen de SHA-256 van het token staat hier (het token zelf staat alleen in de mail), max. 1 open token per account en soort,
-- korte geldigheid, één keer te gebruiken. Geen rechten voor anon/authenticated; alleen de service role (device-auth).
create table if not exists public.account_action_tokens (
  token_hash text primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  kind       text not null check (kind in ('delete_account', 'export_account')),
  expires_at timestamptz not null,
  used_at    timestamptz,
  created_at timestamptz not null default now()
);
alter table public.account_action_tokens enable row level security;
revoke all on public.account_action_tokens from anon, authenticated;
create index if not exists account_action_tokens_user_idx on public.account_action_tokens (user_id, kind);

-- Nieuw token klaarzetten: eerdere open tokens van dit account en deze soort vervallen meteen (alleen de laatste mail werkt).
create or replace function public.bingr_action_token_create(p_user uuid, p_kind text, p_hash text, p_ttl_seconds int)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare v_exp timestamptz := now() + make_interval(secs => least(greatest(coalesce(p_ttl_seconds, 900), 60), 3600));
begin
  if p_hash is null or length(p_hash) <> 64 then raise exception 'bad_token_hash' using errcode = '22023'; end if;
  delete from public.account_action_tokens where user_id = p_user and kind = p_kind and used_at is null;
  delete from public.account_action_tokens where expires_at < now() - interval '1 day';
  insert into public.account_action_tokens (token_hash, user_id, kind, expires_at) values (p_hash, p_user, p_kind, v_exp);
  return v_exp;
end $$;
-- Token gebruiken: atomisch (één keer). Terug het account, of null bij onbekend, verlopen of al gebruikt.
create or replace function public.bingr_action_token_use(p_hash text, p_kind text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_user uuid;
begin
  update public.account_action_tokens set used_at = now()
    where token_hash = p_hash and kind = p_kind and used_at is null and expires_at > now()
    returning user_id into v_user;
  return v_user;
end $$;
-- Heeft dit account een wachtwoord? (Alleen ja/nee, nooit de hash.) Accounts zonder wachtwoord (magic link, tv-koppeling)
-- bevestigen verwijderen per mail.
create or replace function public.bingr_has_password(p_user uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select coalesce((select nullif(u.encrypted_password, '') is not null from auth.users u where u.id = p_user), false)
$$;
revoke all on function public.bingr_action_token_create(uuid, text, text, int) from public, anon, authenticated;
revoke all on function public.bingr_action_token_use(text, text) from public, anon, authenticated;
revoke all on function public.bingr_has_password(uuid) from public, anon, authenticated;
grant execute on function public.bingr_action_token_create(uuid, text, text, int) to service_role;
grant execute on function public.bingr_action_token_use(text, text) to service_role;
grant execute on function public.bingr_has_password(uuid) to service_role;

-- Opruimen voor alle accounts (build 235: DE ENIGE definitie; eerder stonden hier vier versies waarvan de laatste won).
-- Verlopen tv-codes, streams zonder ping (> 1 dag), kijkgeschiedenis (> 8 dagen), oude limiettellers, inlogpogingen, actieve
-- dagen (> 400 dagen), het beheerlogboek (> 1 jaar), kijkstatistieken (> 400 dagen), de maandaggregatie (watch_month, 13 maanden)
-- en de tellers van de inlogbescherming per account. Draait via pg_cron (taak bingr-cleanup, onderaan dit bestand), niet meer
-- "bij toeval" vanuit device-auth. Een nieuwe opruimregel komt ALLEEN hier bij.
create or replace function public.bingr_cleanup() returns void
language sql security definer set search_path = public as $$
  delete from public.device_codes where expires_at < now();
  delete from public.account_streams where last_ping < now() - interval '1 day';
  delete from public.account_watch_log where started_at < now() - interval '8 days';
  delete from public.rate_limits where bucket < now() - interval '10 minutes';
  delete from public.admin_login_attempts where window_start < now() - interval '1 day' and (locked_until is null or locked_until < now());
  delete from public.account_logins where day < (now() at time zone 'utc')::date - 400;
  delete from public.admin_audit where created_at < now() - interval '1 year';
  delete from public.account_watch_stats where day < (now() at time zone 'utc')::date - 400;
  delete from public.watch_month where month < public.bingr_watch_month_cutoff(now());
  delete from public.recap_deliveries where month < public.bingr_watch_month_cutoff(now());
  delete from public.auth_password_failures where updated_at < now() - interval '1 day' and (locked_until is null or locked_until < now());
  delete from public.account_action_tokens where expires_at < now() - interval '1 day';
$$;
revoke all on function public.bingr_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_cleanup() to service_role;

-- Limiet alleen bekijken (zonder te tellen): zelfde venster en bucket als bingr_rate_hit. Voor device-auth: foute
-- koppelcodes per IP/account (alleen fouten tellen, maar elke aanvraag controleren). Terug: true = nog onder p_max.
create or replace function public.bingr_rate_peek(p_key text, p_max int, p_window int default 60) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare n int; w int := greatest(coalesce(p_window, 60), 1); b timestamptz;
begin
  if w = 60 then b := date_trunc('minute', now());
  else b := to_timestamp(floor(extract(epoch from now()) / w) * w + case when w > 60 then w else 0 end);
  end if;
  select hits into n from public.rate_limits where key = p_key and bucket = b;
  return coalesce(n, 0) < p_max;
end $$;
revoke all on function public.bingr_rate_peek(text, int, int) from public, anon, authenticated;
grant execute on function public.bingr_rate_peek(text, int, int) to service_role;

-- ============================================================================================================
-- Build 146: alles versleuteld (docs/ACCOUNT.md, "Build 146"). Profielen, pincodes (als hash in de versleutelde state),
-- kijkgegevens, supportberichten en diagnose-bijlagen staan niet meer leesbaar in de database. Versleutelen gebeurt in de
-- Edge Functions met BINGR_SOURCES_KEY (AES-256-GCM, _shared/sealed.ts); de database ziet alleen `enc1:…` of base64.
-- >>> unittest profiles
-- 1. Profielen: account_data.sealed = seal({profiles}) is de bron van waarheid (device-auth get_profiles/put_profiles).
--    account_data.profiles blijft alleen een leesbare kopie voor apps van build 145 en ouder, zolang die er zijn:
--    app_settings.profiles_legacy = "mirror" (standaard: altijd een kopie) | "auto" (alleen voor accounts met een apparaat
--    < build 146 of een directe schrijfactie in de laatste 30 dagen) | "off" (geen kopie meer; rechtstreeks schrijven via
--    REST geweigerd). profile_count = aantal profielen zonder tombstones (beheer); legacy_at = laatste directe schrijfactie
--    van een oude app/pagina; plain_cleared = de kopie is bewust leeg gemaakt (profiles = []).
alter table public.account_data add column if not exists sealed text;
alter table public.account_data add column if not exists sealed_at timestamptz;
alter table public.account_data add column if not exists profile_count int;
alter table public.account_data add column if not exists legacy_at timestamptz;
alter table public.account_data add column if not exists plain_cleared boolean not null default false;

-- Rechtstreeks schrijven door een app (PostgREST met de sessie van de gebruiker, rol authenticated): de versleutelde lijst
-- en de beheervelden kan de app niet aanraken; legacy_at en profile_count worden gezet. Met profiles_legacy = "off":
-- weigeren (42501 -> PostgREST 403, hint bingr_profiles_moved). Schrijven door de functies (service role) gaat ongemoeid.
-- build 201: heeft dit account Lifetime (of een lopend abonnement)? Zelfde betekenis als effectivePlanRow in de functies: een
-- abonnementsspiegel of tijdelijke sandbox-Lifetime met premium_until voorbij telt niet. Zonder tabel account_plans (unittest)
-- of zonder account: true (dan niets weghalen).
create or replace function public.bingr_is_lifetime(p_user uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare r record;
begin
  if to_regclass('public.account_plans') is null then return true; end if;
  select plan, source, premium_until into r from public.account_plans where user_id = p_user;
  if not found or r.plan is distinct from 'lifetime' then return false; end if;
  if r.source = 'subscription' or (r.source = 'purchase' and r.premium_until is not null) then
    return r.premium_until is not null and r.premium_until > now();
  end if;
  return true;
end $$;
revoke all on function public.bingr_is_lifetime(uuid) from public, anon, authenticated;
grant execute on function public.bingr_is_lifetime(uuid) to service_role;
create or replace function public.bingr_account_data_legacy() returns trigger
language plpgsql security definer set search_path = public as $$
declare role text := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'role', '');
  mode text;
begin
  if role not in ('authenticated', 'anon') then return new; end if;
  select value #>> '{}' into mode from public.app_settings where key = 'profiles_legacy';
  if coalesce(mode, 'mirror') = 'off' then
    raise exception 'profiles_moved' using errcode = '42501', hint = 'bingr_profiles_moved',
      detail = 'Profiles are stored via device-auth (get_profiles / put_profiles) since build 146.';
  end if;
  -- build 201: kinderprofielen horen bij Lifetime (zelfde regel als put_profiles in device-auth): een account zonder Lifetime kan
  -- via deze rechtstreekse route geen NIEUW kinderprofiel toevoegen of een profiel kinderprofiel maken (`kids` wordt weggehaald);
  -- een kinderprofiel dat al in de bestaande kopie stond, blijft staan.
  if jsonb_typeof(new.profiles) = 'array' and not public.bingr_is_lifetime(new.user_id) then
    new.profiles := coalesce((
      select jsonb_agg(case
        when e->>'kids' = 'true' and coalesce(e->>'deleted', 'false') <> 'true' and not exists (
          select 1 from jsonb_array_elements(case when tg_op = 'UPDATE' and jsonb_typeof(old.profiles) = 'array' then old.profiles else '[]'::jsonb end) o
           where jsonb_typeof(o) = 'object' and lower(o->>'id') = lower(e->>'id') and o->>'kids' = 'true' and coalesce(o->>'deleted', 'false') <> 'true')
        then e - 'kids' else e end order by n)
      from jsonb_array_elements(new.profiles) with ordinality as t(e, n)), '[]'::jsonb);
  end if;
  if tg_op = 'UPDATE' then
    new.sealed := old.sealed; new.sealed_at := old.sealed_at;
  else
    new.sealed := null; new.sealed_at := null;
  end if;
  new.legacy_at := now();
  new.plain_cleared := false;
  new.profile_count := (select count(*) from jsonb_array_elements(case when jsonb_typeof(new.profiles) = 'array' then new.profiles else '[]'::jsonb end) e
    where jsonb_typeof(e) = 'object' and coalesce(e->>'deleted', 'false') <> 'true');
  return new;
end $$;
revoke all on function public.bingr_account_data_legacy() from public, anon, authenticated;
drop trigger if exists bingr_account_data_legacy on public.account_data;
create trigger bingr_account_data_legacy before insert or update on public.account_data
  for each row execute function public.bingr_account_data_legacy();

-- Aantal profielen voor het beheer: de kolom (gezet door device-auth en de trigger), anders zoals voorheen uit de lijst.
create or replace function public.bingr_profile_count(a public.account_data) returns int
language sql stable set search_path = public as $$
  select coalesce(a.profile_count, (select count(*)::int from jsonb_array_elements(case when jsonb_typeof(a.profiles) = 'array' then a.profiles else '[]'::jsonb end) e
    where jsonb_typeof(e) = 'object' and coalesce(e->>'deleted', 'false') <> 'true'));
$$;
revoke all on function public.bingr_profile_count(public.account_data) from public, anon, authenticated;
grant execute on function public.bingr_profile_count(public.account_data) to service_role;

insert into public.app_settings (key, value) values ('profiles_legacy', '"mirror"'::jsonb) on conflict (key) do nothing;
-- Build 148: eenmalig van "mirror" naar "auto" (bingr.online en support.bingr.online gebruiken get_profiles/put_profiles;
-- leesbare kopie alleen nog voor accounts met een apparaat ouder dan build 146). Het merkteken profiles_legacy_auto_148
-- zorgt dat een latere deploy een handmatige terugzetting (naar "mirror") niet overschrijft.
do $$
begin
  if exists (select 1 from public.app_settings where key = 'profiles_legacy_auto_148') then return; end if;
  update public.app_settings set value = '"auto"'::jsonb where key = 'profiles_legacy' and value = '"mirror"'::jsonb;
  insert into public.app_settings (key, value) values ('profiles_legacy_auto_148', jsonb_build_object('at', now()));
end $$;
-- Rechten van oude apps: alleen user_id, profiles en updated_at (staat ook bij de beveiligingsadvisor onderaan).
revoke select, insert, update on public.account_data from authenticated;
grant select (user_id, profiles, updated_at), insert (user_id, profiles, updated_at), update (user_id, profiles, updated_at)
  on public.account_data to authenticated;

-- Stand van de overgang (beheer en de workflow Backend): alleen aantallen.
create or replace function public.bingr_profiles_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'mode', coalesce((select value #>> '{}' from public.app_settings where key = 'profiles_legacy'), 'mirror'),
    'accounts', (select count(*) from public.account_data),
    'sealed', (select count(*) from public.account_data where sealed is not null),
    'unsealed', (select count(*) from public.account_data where sealed is null and jsonb_typeof(profiles) = 'array' and jsonb_array_length(profiles) > 0),
    'plain', (select count(*) from public.account_data where not plain_cleared and jsonb_typeof(profiles) = 'array' and jsonb_array_length(profiles) > 0),
    'legacy_writes_30d', (select count(*) from public.account_data where legacy_at > now() - interval '30 days'),
    'old_devices', (select count(*) from public.account_devices where coalesce(substring(app_version from '\((\d{1,7})\)\s*$')::int, 0) < 146),
    'accounts_with_old_devices', (select count(distinct user_id) from public.account_devices where coalesce(substring(app_version from '\((\d{1,7})\)\s*$')::int, 0) < 146)
  );
$$;
revoke all on function public.bingr_profiles_status() from public, anon, authenticated;
grant execute on function public.bingr_profiles_status() to service_role;
-- <<< unittest profiles

-- 2. Kijkgegevens: bestaande statistiekrijen versleutelen (onderhoud door device-auth, actie maint_seal). Per rij:
--    nieuwe sleutel (een titelsleutel 't:…' wordt 'h:<HMAC>'), versleutelde titel en profielnaam. Bestaat de nieuwe
--    sleutel al voor die dag (twee oude rijen met dezelfde HMAC), dan worden ze opgeteld. p_rows: [{user_id, profile_id,
--    day, kind, old_key, new_key, title, profile_name}].
-- >>> unittest stats-seal
create or replace function public.bingr_stats_seal(p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select * from jsonb_to_recordset(coalesce(p_rows, '[]'::jsonb))
    as x(user_id uuid, profile_id text, day date, kind text, old_key text, new_key text, title text, profile_name text)
  loop
    if r.new_key is null or r.new_key = '' then continue; end if;
    if r.new_key = r.old_key then
      update public.account_watch_stats set title = r.title, profile_name = r.profile_name
      where user_id = r.user_id and profile_id = r.profile_id and day = r.day and kind = r.kind and item_key = r.old_key;
    else
      insert into public.account_watch_stats as w (user_id, profile_id, profile_name, day, kind, item_key, title, episodes, minutes, plays, updated_at)
      select s.user_id, s.profile_id, r.profile_name, s.day, s.kind, r.new_key, r.title, s.episodes, s.minutes, s.plays, s.updated_at
      from public.account_watch_stats s
      where s.user_id = r.user_id and s.profile_id = r.profile_id and s.day = r.day and s.kind = r.kind and s.item_key = r.old_key
      on conflict (user_id, profile_id, day, kind, item_key) do update set
        minutes = w.minutes + excluded.minutes, plays = w.plays + excluded.plays,
        episodes = (select coalesce((array_agg(distinct e))[1:500], '{}'::text[]) from unnest(w.episodes || excluded.episodes) e),
        title = coalesce(w.title, excluded.title), profile_name = coalesce(w.profile_name, excluded.profile_name),
        updated_at = greatest(w.updated_at, excluded.updated_at);
      delete from public.account_watch_stats
      where user_id = r.user_id and profile_id = r.profile_id and day = r.day and kind = r.kind and item_key = r.old_key;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.bingr_stats_seal(jsonb) from public, anon, authenticated;
grant execute on function public.bingr_stats_seal(jsonb) to service_role;
-- <<< unittest stats-seal

-- Wat nog leesbaar is (voor het onderhoud, in porties; alleen sleutels en de leesbare waarden die versleuteld moeten worden).
create or replace function public.bingr_unsealed(p_what text, p_limit int default 200) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare lim int := least(greatest(coalesce(p_limit, 200), 1), 1000);
begin
  if p_what = 'stats' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select user_id, profile_id, day, kind, item_key, title, profile_name from public.account_watch_stats
      where (title is not null and title not like 'enc1:%') or (profile_name is not null and profile_name not like 'enc1:%') or item_key like 't:%'
      limit lim) x), '[]'::jsonb);
  elsif p_what = 'log' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select id, title, profile_name, device_name from public.account_watch_log
      where (title is not null and title not like 'enc1:%') or (profile_name is not null and profile_name not like 'enc1:%')
         or (device_name is not null and device_name not like 'enc1:%')
      limit lim) x), '[]'::jsonb);
  elsif p_what = 'streams' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select user_id, device_id, title, kind, content_id, series_id, series_title, profile_name from public.account_streams
      where not stat_sealed limit lim) x), '[]'::jsonb);
  elsif p_what = 'messages' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select id, body from public.support_messages where author in ('customer', 'support', 'note') and body not like 'enc1:%'
      limit lim) x), '[]'::jsonb);
  elsif p_what = 'inbox_log' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select id, sender, subject, detail from public.support_inbox_log
      where (sender is not null and sender not like 'enc1:%') or (subject is not null and subject not like 'enc1:%')
         or (detail is not null and detail not like 'enc1:%')
      limit lim) x), '[]'::jsonb);
  end if;
  return '[]'::jsonb;
end $$;
revoke all on function public.bingr_unsealed(text, int) from public, anon, authenticated;
grant execute on function public.bingr_unsealed(text, int) to service_role;

-- 3. Support uit de app (device-auth/support build 146): diagnose-bijlage per bericht (versleuteld, `enc1:…`) en het
--    apparaat van het ticket uit de bijlage (soort en model; geen persoonsgegevens, leesbaar voor het overzicht in het beheer).
alter table public.support_messages add column if not exists diagnostics text;
alter table public.support_messages drop constraint if exists support_messages_source_chk;
alter table public.support_messages add constraint support_messages_source_chk check (source is null or source in ('web', 'email', 'admin', 'app'));
alter table public.support_tickets add column if not exists device_type text;
alter table public.support_tickets add column if not exists device_model text;
alter table public.support_tickets add column if not exists source text;
do $$ begin
  alter table public.support_tickets add constraint support_tickets_device_type_chk
    check (device_type is null or device_type in ('phone', 'tablet', 'tv', 'desktop', 'browser'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.support_tickets add constraint support_tickets_source_chk check (source is null or source in ('web', 'email', 'app'));
exception when duplicate_object then null; end $$;

-- 4. Pushmelding bij een antwoord van support (kind support_reply; payload versleuteld in payload.sealed).
alter table public.push_messages drop constraint if exists push_messages_kind_check;
alter table public.push_messages add constraint push_messages_kind_check check (kind in ('release', 'admin', 'reminder', 'support_reply'));

-- ============================================================================================================
-- Beveiligingsadvisor van Supabase (docs/ACCOUNT.md "Inlogbescherming"; Backend controleert hem na elke deploy):
-- 1. account_data: alleen wat de apps nodig hebben (authenticated lezen/toevoegen/wijzigen via RLS; anon niets, geen
--    delete/truncate; verwijderen gaat via device-auth met de service role).
revoke all on public.account_data from anon;
revoke delete, truncate, references, trigger on public.account_data from authenticated;
-- build 146: alleen de kolommen van oude apps (user_id, profiles, updated_at); de versleutelde lijst (sealed) en de
-- beheervelden zijn niet te lezen of te schrijven met de sessie van een gebruiker.
revoke select, insert, update on public.account_data from authenticated;
grant select (user_id, profiles, updated_at), insert (user_id, profiles, updated_at), update (user_id, profiles, updated_at)
  on public.account_data to authenticated;
-- 2. RLS-policies met (select auth.uid()): één keer per query uitgerekend i.p.v. per rij (performance-advisor
--    auth_rls_initplan); zelfde betekenis.
drop policy if exists "eigen gegevens lezen" on public.account_data;
drop policy if exists "eigen gegevens schrijven" on public.account_data;
drop policy if exists "eigen gegevens wijzigen" on public.account_data;
create policy "eigen gegevens lezen"    on public.account_data for select to authenticated using (user_id = (select auth.uid()));
create policy "eigen gegevens schrijven" on public.account_data for insert to authenticated with check (user_id = (select auth.uid()));
create policy "eigen gegevens wijzigen" on public.account_data for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists "eigen abonnement lezen" on public.account_plans;
create policy "eigen abonnement lezen" on public.account_plans for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "eigen aankopen lezen" on public.billing_purchases;
create policy "eigen aankopen lezen" on public.billing_purchases for select to authenticated using (user_id = (select auth.uid()));
-- 3. Geen enkele security-definer-functie in public is via de Data API (/rest/v1/rpc) uit te voeren door anon of
--    authenticated (advisor anon/authenticated_security_definer_function_executable). Triggers en event-triggers hebben
--    dat recht niet nodig. De service role behoudt wat hij had. Functies van extensies blijven ongemoeid.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig, has_function_privilege('service_role', p.oid, 'execute') as svc
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prosecdef
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
      and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))
  loop
    begin
      if f.svc then execute format('grant execute on function %s to service_role', f.sig); end if;
      execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    exception when others then
      raise warning 'rechten % niet aangepast: %', f.sig, sqlerrm;
    end;
  end loop;
end $$;

-- ============================================================================================================
-- Build 147 (server): GitHub-build-monitors kijken alleen naar de echte build- en aanleverjob(s), en LG webOS.
-- Doel van gh_workflow: "repo|workflow|branch|job1,job2" (functie status, checks.ts/logic.ts). Eén mislukte run =
-- verminderd; storing pas na 2 mislukte runs op rij of als een mislukte build langer dan 2 uur de laatste is.
-- Geannuleerde en lopende runs tellen niet; test- en rooktest-jobs (sdk27, emulator, smoke) ook niet.
--   apple       iptv-ios-appletv build.yml  job build        (niet sdk27)
--   windows     bingr-windows    build.yml  job windows
--   android-ci  bingr-android    build.yml  jobs apk, tizen  (bouwen en aanleveren van APK en .wgt; niet de Rooktest)
--   webos       bingr-webos      build.yml  job build        (telt pas mee zodra de workflow bestaat: 404 = overslaan)
update public.status_monitors set target = 'LRvdLinden/iptv-ios-appletv|build.yml|main|build'
 where id = 'apple' and kind = 'gh_workflow' and target = 'LRvdLinden/iptv-ios-appletv|build.yml|main';
update public.status_monitors set target = 'LRvdLinden/bingr-windows|build.yml|main|windows'
 where id = 'windows' and kind = 'gh_workflow' and target = 'LRvdLinden/bingr-windows|build.yml|main';
insert into public.status_monitors (id, name_nl, name_en, grp, kind, target, keyword, interval_min, public, enabled, builtin, sort) values
  ('android-ci', 'Android-build (GitHub)', 'Android build (GitHub)', 'apps', 'gh_workflow', 'LRvdLinden/bingr-android|build.yml|main|apk', null, 15, false, true, true, 15)
on conflict (id) do nothing;
-- upgrade-link: webos erbij (standaard aan, zoals de andere tv's)
update public.app_settings set value = value || '{"webos": true}'::jsonb
 where key = 'upgrade_link' and not (value ? 'webos');
-- Storingen die door de oude logica (elke controle van dezelfde rode run telde als fout) openstaan, sluiten vanzelf:
-- dezelfde run geeft nu "verminderd" (ok), en na 2 goede controles gaat de storing en de automatische melding dicht.

-- ============================================================================================================
-- Apple-build (server, geen changelog): build.yml heeft geen simulator-rooktests meer en is gesplitst in de jobs
-- `aanleveren` (Xcode-project versleuteld naar bingr-inbox) en `compileren` (iOS, tvOS, macOS en de zelftest). De monitor
-- apple telt die twee jobs; oude runs met de job `build` tellen via de terugval (alle jobs behalve test-jobs) nog mee.
update public.status_monitors set target = 'LRvdLinden/iptv-ios-appletv|build.yml|main|aanleveren,compileren'
 where id = 'apple' and kind = 'gh_workflow' and target = 'LRvdLinden/iptv-ios-appletv|build.yml|main|build';

-- ============================================================================================================
-- Samsung TV (Tizen) en LG-tv (webOS) worden niet meer ondersteund (server). De monitors daarvan staan
-- niet meer in de standaardlijst hierboven en gaan uit en uit de statuspagina. Ze worden NIET verwijderd: de rijen,
-- controles en storingen (geschiedenis) blijven in de database staan. Ook apparaten, tickets en instellingen met
-- platform tizen/webos blijven bewaard; de Android-build telt alleen nog de job apk.
update public.status_monitors set enabled = false, public = false
 where (id in ('wgt', 'webos', 'ipk')
        or (kind = 'build' and lower(target) in ('tizen', 'webos'))
        or (kind = 'gh_workflow' and lower(target) like 'lrvdlinden/bingr-webos|%'))
   and (enabled or public);
update public.status_monitors set target = 'LRvdLinden/bingr-android|build.yml|main|apk'
 where id = 'android-ci' and kind = 'gh_workflow' and target = 'LRvdLinden/bingr-android|build.yml|main|apk,tizen';

-- ============================================================================================================
-- Windows-download van de statuspagina (server): de monitor exe (soort head, dl.php?app=windows) en een eventuele
-- opslagmonitor (soort build, doel windows) gaan uit en uit de statuspagina. NIET verwijderd: rijen en geschiedenis
-- blijven staan. De monitor windows (GitHub-build), de downloadknop en dl.php blijven gewoon werken.
update public.status_monitors set enabled = false, public = false
 where (id = 'exe'
        or (kind = 'head' and lower(target) like '%dl.php?app=windows%')
        or (kind = 'build' and lower(target) = 'windows'))
   and (enabled or public);

-- ============================================================================================================
-- Versies bij de downloadknoppen op bingr.online (server): app_settings.release_channels, per platform apple en android
-- (android = ook Android TV, Google TV en Fire TV) {live: {version, build, date?} | null, beta: {version, build, date?,
-- label: "TestFlight"|"Beta"} | null}, plus updatedAt. Schrijven alleen via het beheer (functie admin, releases_set);
-- openbaar lezen alleen via de functie status (?action=releases, releases.ts), die alleen deze velden doorgeeft.
-- app_settings blijft dicht voor anon en authenticated. Een bestaande waarde blijft staan.
insert into public.app_settings (key, value) values
  ('release_channels', '{"apple": {"live": null, "beta": null}, "android": {"live": null, "beta": null}, "updatedAt": null}'::jsonb)
on conflict (key) do nothing;

-- ============================================================================================================
-- Betrouwbaar versturen van pushmeldingen (server). Oorzaak van de mislukte Apple-meldingen: elke instantie van de functie
-- push maakte een eigen APNs-providertoken (en 20 workers tegelijk elk nog een), waarna Apple de meeste meldingen weigerde
-- met 429 TooManyProviderTokenUpdates (Apple: hoogstens één nieuw token per 20 minuten).
-- 1. push_provider_tokens: één gedeeld providertoken per sleutel (name = 'apns:<key-id>'), versleuteld (BINGR_SOURCES_KEY),
--    hergebruikt tot 50 minuten oud. Alleen de functie push (service role) leest en schrijft.
create table if not exists public.push_provider_tokens (
  name       text primary key,
  iat        bigint not null,
  sealed     text not null,
  updated_at timestamptz not null default now()
);
alter table public.push_provider_tokens enable row level security;
revoke all on public.push_provider_tokens from anon, authenticated;
-- Bewaren, tenzij er al een even nieuw of nieuwer token staat; geeft het token dat nu geldt {iat, sealed}.
create or replace function public.bingr_push_token_put(p_name text, p_iat bigint, p_sealed text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  insert into public.push_provider_tokens as t (name, iat, sealed) values (p_name, p_iat, p_sealed)
  on conflict (name) do update set iat = excluded.iat, sealed = excluded.sealed, updated_at = now() where t.iat < excluded.iat;
  select jsonb_build_object('iat', iat, 'sealed', sealed) into r from public.push_provider_tokens where name = p_name;
  return r;
end $$;
-- 2. Mislukte bezorgingen van een bericht opnieuw proberen (beheer, knop "Mislukte opnieuw proberen"; functie push actie
--    admin_retry): alleen 'failed' met een apparaat dat nog bestaat, niet te laat/apparaat weg, niet voor herinneringen.
--    Pogingen weer op 0. -> aantal opnieuw in de wachtrij.
create or replace function public.bingr_push_retry(p_message bigint) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update public.push_deliveries d set state = 'queued', attempts = 0, next_at = null, error = null, claimed_at = null
  from public.push_messages m
  where m.id = d.message_id and d.message_id = p_message and m.kind <> 'reminder'
    and d.state = 'failed' and d.device_ref is not null
    and coalesce(d.error, '') not in ('too_late', 'device_removed', 'unknown_channel');
  get diagnostics n = row_count;
  if n > 0 then perform public.bingr_push_refresh(array[p_message]); end if;
  return n;
end $$;
revoke all on function public.bingr_push_token_put(text, bigint, text) from public, anon, authenticated;
revoke all on function public.bingr_push_retry(bigint) from public, anon, authenticated;
grant execute on function public.bingr_push_token_put(text, bigint, text) to service_role;
grant execute on function public.bingr_push_retry(bigint) to service_role;

-- ============================================================================================================
-- Build 157: apparatenlimiet Gratis direct afdwingen (docs/ACCOUNT.md, "Build 157" → "Server"). Een Gratis-account zonder
-- eigen max_devices met meer apparaten dan p_limit houdt de p_limit apparaten die het laatst actief waren (last_seen_at,
-- dan created_at); de rest gaat weg met hun sessie en lopende stream, zodat hun heartbeat {revoked:true} geeft en ze
-- uitloggen. Lifetime en eigen limieten uit het beheer blijven onaangeroerd. p_user null = alle accounts (workflow Backend,
-- bij elke deploy; herhaalbaar), anders één account (device-auth register_device en heartbeat). Geeft alleen aantallen.
-- De limiet komt van de aanroeper (supabase/functions/_shared/plans.ts, PLAN_DEFAULTS.free.devices).
-- >>> unittest devices157
create or replace function public.bingr_enforce_free_devices(p_limit int, p_user uuid default null)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare r record; n int; acc int := 0; dev int := 0;
begin
  if p_limit is null or p_limit < 1 then return jsonb_build_object('accounts', 0, 'devices', 0); end if;
  for r in
    select d.user_id from public.account_devices d
    left join public.account_plans p on p.user_id = d.user_id
    where (p_user is null or d.user_id = p_user)
      and coalesce(p.plan, 'free') = 'free' and p.max_devices is null
    group by d.user_id having count(*) > p_limit
  loop
    -- zelfde slot als bingr_register_device, zodat een gelijktijdige login niet tussendoor telt
    perform pg_advisory_xact_lock(hashtextextended('bingr.devices:' || r.user_id::text, 0));
    with keep as (
      select device_id from public.account_devices where user_id = r.user_id
      order by last_seen_at desc, created_at desc, device_id limit p_limit
    ), gone as (
      delete from public.account_devices d where d.user_id = r.user_id and d.device_id not in (select device_id from keep)
      returning d.device_id, d.session_id
    ), s as (
      -- alleen sessies die geen gebleven apparaat meer gebruikt (twee rijen met dezelfde sessie: de gebleven blijft ingelogd)
      delete from auth.sessions where id in (select session_id from gone where session_id is not null)
        and id not in (select k.session_id from public.account_devices k where k.user_id = r.user_id
                       and k.device_id in (select device_id from keep) and k.session_id is not null)
      returning 1
    ), st as (
      delete from public.account_streams a where a.user_id = r.user_id and a.device_id in (select device_id from gone) returning 1
    )
    select count(*) into n from gone;
    if n > 0 then acc := acc + 1; dev := dev + n; end if;
  end loop;
  return jsonb_build_object('accounts', acc, 'devices', dev);
end $$;
revoke all on function public.bingr_enforce_free_devices(int, uuid) from public, anon, authenticated;
grant execute on function public.bingr_enforce_free_devices(int, uuid) to service_role;
-- <<< unittest devices157

-- ============================================================================================================
-- Build 167: Bingr wordt alleen Lifetime (docs/ACCOUNT.md, "Build 167: alleen Lifetime"). Herhaalbaar.
-- Instellingen (app_settings, alleen service role; het beheer zet ze met bingr_admin_lifetime_settings):
--   lifetime_only = {enabled, announce_at, cutover_at, discount_pct, code_valid_until, trial_days, new_paid_from?, new_paid_from_apple?};
--                   standaard uit = alles zoals nu (build 168: new_paid_from* ontbreken of null = uit)
--   iap           = {apple}: koopknop (StoreKit) in de Apple-apps; standaard false
--   upgrade_link.apple_eu: EU External Purchase Link in de Apple-apps; standaard false
-- >>> unittest lifetime
insert into public.app_settings (key, value) values
  -- aanvulling 2: vaste overgang op 1 december 2026 00:00 (Amsterdam); de code werkt t/m 30 november 23:59
  ('lifetime_only', '{"enabled": false, "announce_at": null, "cutover_at": "2026-12-01T00:00:00+01:00", "discount_pct": 30, "code_valid_until": "2026-12-01T00:00:00+01:00", "trial_days": 0}'::jsonb),
  ('iap', '{"apple": false}'::jsonb)
on conflict (key) do nothing;
update public.app_settings set value = value || '{"apple_eu": false}'::jsonb, updated_at = now()
 where key = 'upgrade_link' and not (value ? 'apple_eu');

-- Kortingscodes: één per Gratis-account, BINGR-XXXX-XXXX, één keer en alleen door dat account, tot en met expires_at.
-- De Stripe-coupon en promotion code maakt de functie billing (actie admin_codes_generate); stripe_mode = test|live van de
-- sleutel waarmee de promotion code is gemaakt. Mail: mailed_at / mail_error, herinnering: reminded_at / remind_error
-- (de *_claimed_at houden een lopende verzendronde vast). Gebruikt: redeemed_at + purchase_id (stripe-webhook).
-- Alleen service role; geen e-mailadressen in deze tabel.
create table if not exists public.lifetime_codes (
  user_id                  uuid primary key references auth.users(id) on delete cascade,
  code                     text not null unique check (code ~ '^BINGR-[ABCDEFGHJKMNPQRSTUVWXYZ2-9]{4}-[ABCDEFGHJKMNPQRSTUVWXYZ2-9]{4}$'),
  stripe_coupon_id         text check (stripe_coupon_id is null or (stripe_coupon_id ~ '^[A-Za-z0-9_-]+$' and char_length(stripe_coupon_id) <= 255)),
  stripe_promotion_code_id text unique check (stripe_promotion_code_id is null or (stripe_promotion_code_id ~ '^promo_[A-Za-z0-9]+$' and char_length(stripe_promotion_code_id) <= 255)),
  stripe_mode              text check (stripe_mode is null or stripe_mode in ('test', 'live')),
  created_at               timestamptz not null default now(),
  expires_at               timestamptz not null,
  mailed_at                timestamptz,
  mail_error               text check (mail_error is null or mail_error ~ '^[a-z0-9_]{1,40}$'),
  mail_claimed_at          timestamptz,
  reminded_at              timestamptz,
  remind_error             text check (remind_error is null or remind_error ~ '^[a-z0-9_]{1,40}$'),
  remind_claimed_at        timestamptz,
  redeemed_at              timestamptz,
  purchase_id              bigint references public.billing_purchases(id) on delete set null
);
alter table public.lifetime_codes enable row level security;
revoke all on public.lifetime_codes from anon, authenticated;
create index if not exists lifetime_codes_open_idx on public.lifetime_codes (created_at) where stripe_promotion_code_id is null;

-- Gratis-account voor de codes en de mail: bevestigd e-mailadres, niet verwijderd, niet geblokkeerd, geen Lifetime.
-- Build 168: en aangemaakt vóór de vroegste ingestelde new_paid_from / new_paid_from_apple (nieuwe accounts moeten eerst
-- kopen; de korting en de mail "Bingr wordt Lifetime" zijn voor bestaande accounts). Beide null = zoals build 167.
create or replace function public.bingr_lifetime_eligible(p_user uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select exists (select 1 from auth.users u where u.id = p_user and u.email is not null and u.email_confirmed_at is not null
                   and u.deleted_at is null and (u.banned_until is null or u.banned_until <= now())
                   and u.created_at < coalesce((select least(nullif(a.value->>'new_paid_from', '')::timestamptz,
                                                                  nullif(a.value->>'new_paid_from_apple', '')::timestamptz)
                                                  from public.app_settings a where a.key = 'lifetime_only'), 'infinity'::timestamptz))
     and not exists (select 1 from public.account_blocks b where b.user_id = p_user and b.lifted_at is null and (b.until is null or b.until > now()))
     and not exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime')
$$;
revoke all on function public.bingr_lifetime_eligible(uuid) from public, anon, authenticated;
grant execute on function public.bingr_lifetime_eligible(uuid) to service_role;

-- Accounts die nog een code moeten krijgen (oudste eerst), max. p_limit.
create or replace function public.bingr_lifetime_candidates(p_limit int) returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select coalesce(jsonb_agg(x.id order by x.created_at), '[]'::jsonb) from (
    select u.id, u.created_at from auth.users u
     where not exists (select 1 from public.lifetime_codes c where c.user_id = u.id) and public.bingr_lifetime_eligible(u.id)
     order by u.created_at limit greatest(least(coalesce(p_limit, 100), 200), 1)) x
$$;
revoke all on function public.bingr_lifetime_candidates(int) from public, anon, authenticated;
grant execute on function public.bingr_lifetime_candidates(int) to service_role;

-- Wie de mail (p_kind 'notice') of de herinnering ('remind') nu mag krijgen: Gratis-account (zie hierboven) met een
-- bruikbare code (promotion code klaar, niet gebruikt, niet verlopen), nog niet verstuurd en zonder blijvende fout.
create or replace function public.bingr_lifetime_mail_due(p_kind text, c public.lifetime_codes) returns boolean
language sql stable security definer set search_path = public as $$
  select c.stripe_promotion_code_id is not null and c.redeemed_at is null and c.expires_at > now()
     and case p_kind
           when 'notice' then c.mailed_at is null and c.mail_error is null
           when 'remind' then c.reminded_at is null and c.remind_error is null
           else false end
     and public.bingr_lifetime_eligible(c.user_id)
$$;
revoke all on function public.bingr_lifetime_mail_due(text, public.lifetime_codes) from public, anon, authenticated;
-- Volgende ontvangers claimen (een ronde die vastliep, telt na 30 minuten niet meer); twee tabbladen versturen nooit dubbel.
create or replace function public.bingr_lifetime_mail_take(p_kind text, p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare n int := greatest(least(coalesce(p_batch, 50), 200), 1); ids uuid[]; rows jsonb;
begin
  if p_kind not in ('notice', 'remind') then return '[]'::jsonb; end if;
  if p_kind = 'notice' then
    select array_agg(user_id) into ids from (
      select c.user_id from public.lifetime_codes c
       where public.bingr_lifetime_mail_due('notice', c) and (c.mail_claimed_at is null or c.mail_claimed_at < now() - interval '30 minutes')
       order by c.created_at limit n for update skip locked) x;
    update public.lifetime_codes set mail_claimed_at = now() where user_id = any(coalesce(ids, '{}'));
  else
    select array_agg(user_id) into ids from (
      select c.user_id from public.lifetime_codes c
       where public.bingr_lifetime_mail_due('remind', c) and (c.remind_claimed_at is null or c.remind_claimed_at < now() - interval '30 minutes')
       order by c.created_at limit n for update skip locked) x;
    update public.lifetime_codes set remind_claimed_at = now() where user_id = any(coalesce(ids, '{}'));
  end if;
  select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', u.raw_user_meta_data->>'lang',
           'first_name', nullif(btrim(u.raw_user_meta_data->>'first_name'), ''), 'code', c.code, 'expires_at', c.expires_at) order by c.created_at)
    into rows from public.lifetime_codes c join auth.users u on u.id = c.user_id where c.user_id = any(coalesce(ids, '{}'));
  return coalesce(rows, '[]'::jsonb);
end $$;
-- Resultaat: sent -> mailed_at/reminded_at; failed -> fout (code, niet opnieuw); retry -> claim weg (volgende ronde opnieuw).
create or replace function public.bingr_lifetime_mail_mark(p_kind text, p_sent uuid[], p_failed uuid[], p_codes text[], p_retry uuid[])
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int; nr int;
begin
  if p_kind = 'notice' then
    update public.lifetime_codes set mailed_at = now(), mail_error = null, mail_claimed_at = null where mailed_at is null and user_id = any(coalesce(p_sent, '{}'));
    get diagnostics ns = row_count;
    update public.lifetime_codes c set mail_error = case when f.code ~ '^[a-z0-9_]{1,40}$' then f.code else 'error' end, mail_claimed_at = null
      from unnest(coalesce(p_failed, '{}'), coalesce(p_codes, '{}')) as f(id, code) where c.user_id = f.id and c.mailed_at is null;
    get diagnostics nf = row_count;
    update public.lifetime_codes set mail_claimed_at = null where mailed_at is null and user_id = any(coalesce(p_retry, '{}'));
    get diagnostics nr = row_count;
  elsif p_kind = 'remind' then
    update public.lifetime_codes set reminded_at = now(), remind_error = null, remind_claimed_at = null where reminded_at is null and user_id = any(coalesce(p_sent, '{}'));
    get diagnostics ns = row_count;
    update public.lifetime_codes c set remind_error = case when f.code ~ '^[a-z0-9_]{1,40}$' then f.code else 'error' end, remind_claimed_at = null
      from unnest(coalesce(p_failed, '{}'), coalesce(p_codes, '{}')) as f(id, code) where c.user_id = f.id and c.reminded_at is null;
    get diagnostics nf = row_count;
    update public.lifetime_codes set remind_claimed_at = null where reminded_at is null and user_id = any(coalesce(p_retry, '{}'));
    get diagnostics nr = row_count;
  else
    return null;
  end if;
  return jsonb_build_object('sent', ns, 'failed', nf, 'retry', nr);
end $$;
revoke all on function public.bingr_lifetime_mail_take(text, int) from public, anon, authenticated;
revoke all on function public.bingr_lifetime_mail_mark(text, uuid[], uuid[], text[], uuid[]) from public, anon, authenticated;
grant execute on function public.bingr_lifetime_mail_take(text, int) to service_role;
grant execute on function public.bingr_lifetime_mail_mark(text, uuid[], uuid[], text[], uuid[]) to service_role;

-- Beheer: alleen totalen (geen adressen of codes). candidates = Gratis-accounts zonder code; pending_stripe = code zonder
-- promotion code; mail_pending / remind_pending = zou nu de mail / herinnering krijgen; expired = verlopen en niet gebruikt.
-- Plus de gastaankopen die nog niet aan een account hangen (unclaimed).
create or replace function public.bingr_admin_lifetime_stats() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select jsonb_build_object(
    'created', (select count(*) from public.lifetime_codes),
    'ready', (select count(*) from public.lifetime_codes where stripe_promotion_code_id is not null),
    'pending_stripe', (select count(*) from public.lifetime_codes where stripe_promotion_code_id is null and redeemed_at is null),
    'mailed', (select count(*) from public.lifetime_codes where mailed_at is not null),
    'mail_error', (select count(*) from public.lifetime_codes where mail_error is not null),
    'reminded', (select count(*) from public.lifetime_codes where reminded_at is not null),
    'remind_error', (select count(*) from public.lifetime_codes where remind_error is not null),
    'redeemed', (select count(*) from public.lifetime_codes where redeemed_at is not null),
    'expired', (select count(*) from public.lifetime_codes where redeemed_at is null and expires_at <= now()),
    'candidates', (select count(*) from auth.users u where not exists (select 1 from public.lifetime_codes c where c.user_id = u.id)
                     and public.bingr_lifetime_eligible(u.id)),
    'mail_pending', (select count(*) from public.lifetime_codes c where public.bingr_lifetime_mail_due('notice', c)),
    'remind_pending', (select count(*) from public.lifetime_codes c where public.bingr_lifetime_mail_due('remind', c)),
    'unclaimed', (select count(*) from public.billing_purchases b where b.user_id is null and b.user_deleted_at is null
                    and b.claimed_at is null and b.status = 'paid'));
$$;
revoke all on function public.bingr_admin_lifetime_stats() from public, anon, authenticated;
grant execute on function public.bingr_admin_lifetime_stats() to service_role;

-- Code en status van één account (beheer, accountdetails; ook in bingr_admin_user als lifetime_code).
-- status: redeemed | expired | mail_error | mailed | ready | pending_stripe
create or replace function public.bingr_lifetime_code_of(p_user uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('code', c.code, 'created_at', c.created_at, 'expires_at', c.expires_at, 'mailed_at', c.mailed_at,
           'mail_error', c.mail_error, 'reminded_at', c.reminded_at, 'redeemed_at', c.redeemed_at,
           'status', case when c.redeemed_at is not null then 'redeemed' when c.expires_at <= now() then 'expired'
                          when c.mail_error is not null then 'mail_error' when c.mailed_at is not null then 'mailed'
                          when c.stripe_promotion_code_id is not null then 'ready' else 'pending_stripe' end)
    from public.lifetime_codes c where c.user_id = p_user
$$;
revoke all on function public.bingr_lifetime_code_of(uuid) from public, anon, authenticated;
grant execute on function public.bingr_lifetime_code_of(uuid) to service_role;

-- Instellingen lezen (alle argumenten null) en schrijven (beheer, actie lifetime_settings). p_lifetime wordt samengevoegd
-- met de huidige waarde en gecontroleerd: enabled boolean, announce_at / cutover_at / code_valid_until null of een tijd,
-- discount_pct 1-90, trial_days 0-90, aanzetten kan alleen met cutover_at. Fout = exception 22023 'bad_lifetime_settings'.
-- Build 168: ook new_paid_from (Android, Android TV, web) en new_paid_from_apple (Apple-apps), null of een tijd: accounts
-- die op of na die datum zijn aangemaakt, moeten op dat platform eerst kopen (alleen als enabled true is).
create or replace function public.bingr_admin_lifetime_settings(p_lifetime jsonb default null, p_iap jsonb default null, p_apple_eu boolean default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare cur jsonb; v jsonb; k text;
begin
  if p_lifetime is not null then
    if jsonb_typeof(p_lifetime) <> 'object' then raise exception 'bad_lifetime_settings' using errcode = '22023'; end if;
    select value into cur from public.app_settings where key = 'lifetime_only';
    v := coalesce(cur, '{}'::jsonb) || p_lifetime;
    for k in select jsonb_object_keys(v) loop
      if k not in ('enabled', 'announce_at', 'cutover_at', 'discount_pct', 'code_valid_until', 'trial_days', 'new_paid_from', 'new_paid_from_apple') then
        raise exception 'bad_lifetime_settings' using errcode = '22023'; end if;
    end loop;
    if jsonb_typeof(v->'enabled') is distinct from 'boolean'
       or coalesce(jsonb_typeof(v->'discount_pct'), '') <> 'number' or (v->>'discount_pct') !~ '^\d{1,2}$' or (v->>'discount_pct')::int not between 1 and 90
       or coalesce(jsonb_typeof(v->'trial_days'), '') <> 'number' or (v->>'trial_days') !~ '^\d{1,2}$' or (v->>'trial_days')::int not between 0 and 90 then
      raise exception 'bad_lifetime_settings' using errcode = '22023';
    end if;
    foreach k in array array['announce_at', 'cutover_at', 'code_valid_until', 'new_paid_from', 'new_paid_from_apple'] loop
      if jsonb_typeof(v->k) not in ('null', 'string') and v ? k then raise exception 'bad_lifetime_settings' using errcode = '22023'; end if;
      if jsonb_typeof(v->k) = 'string' then
        begin perform (v->>k)::timestamptz; exception when others then raise exception 'bad_lifetime_settings' using errcode = '22023'; end;
      end if;
    end loop;
    if (v->>'enabled')::boolean and coalesce(v->>'cutover_at', '') = '' then raise exception 'bad_lifetime_settings' using errcode = '22023'; end if;
    insert into public.app_settings (key, value, updated_at) values ('lifetime_only', v, now())
      on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
  if p_iap is not null then
    if jsonb_typeof(p_iap) <> 'object' or jsonb_typeof(p_iap->'apple') is distinct from 'boolean' then
      raise exception 'bad_lifetime_settings' using errcode = '22023'; end if;
    insert into public.app_settings (key, value, updated_at) values ('iap', jsonb_build_object('apple', (p_iap->>'apple')::boolean), now())
      on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
  if p_apple_eu is not null then
    insert into public.app_settings (key, value, updated_at) values ('upgrade_link', jsonb_build_object('apple_eu', p_apple_eu), now())
      on conflict (key) do update set value = public.app_settings.value || jsonb_build_object('apple_eu', p_apple_eu), updated_at = now();
  end if;
  return jsonb_build_object(
    'lifetime_only', (select value from public.app_settings where key = 'lifetime_only'),
    'iap', (select value from public.app_settings where key = 'iap'),
    'upgrade_link', (select value from public.app_settings where key = 'upgrade_link'));
end $$;
revoke all on function public.bingr_admin_lifetime_settings(jsonb, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.bingr_admin_lifetime_settings(jsonb, jsonb, boolean) to service_role;

-- ---- gastaankopen koppelen (aanvulling 1: eerst betalen, dan het account) ----
-- SHA-256 (hex) van het getrimde kleine-letter-e-mailadres; gelijk aan emailHash in _shared/billing.ts.
create or replace function public.bingr_email_hash(p_email text) returns text
language sql immutable set search_path = '' as $$
  select case when p_email is null then null else encode(sha256(convert_to(lower(btrim(p_email)), 'UTF8')), 'hex') end
$$;
-- Intern: een betaalde, nog niet gekoppelde aankoop aan een account hangen en Lifetime geven (source purchase). Lifetime
-- uit het beheer of cadeau (admin/legacy) blijft zoals hij is; eigen limieten blijven. Terug: true als gekoppeld.
create or replace function public.bingr_billing_attach(p_purchase bigint, p_user uuid, p_by text) returns boolean
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  update public.billing_purchases set user_id = p_user, claimed_at = now(), updated_at = now()
   where id = p_purchase and user_id is null and user_deleted_at is null and status = 'paid'
  returning id, provider, stripe_session_id into b;
  if not found then return false; end if;
  insert into public.account_plans (user_id, plan, source, granted_by, note, updated_at)
  values (p_user, 'lifetime', 'purchase', p_by, left('Gekoppelde aankoop ' || coalesce(b.stripe_session_id, b.id::text), 500), now())
  on conflict (user_id) do update set plan = 'lifetime', source = 'purchase', granted_by = excluded.granted_by, note = excluded.note, updated_at = now()
   where public.account_plans.plan <> 'lifetime' or public.account_plans.source in ('purchase', 'subscription');
  return true;
end $$;
revoke all on function public.bingr_billing_attach(bigint, uuid, text) from public, anon, authenticated, service_role;
-- Claimtoken inwisselen (billing claim): {result: claimed | already_yours | owned_by_other_account | expired | revoked | invalid}.
-- Het token werkt één keer (daarna alleen nog already_yours voor hetzelfde account) en 30 dagen (claim_expires_at).
create or replace function public.bingr_billing_claim(p_user uuid, p_token_hash text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if p_user is null or coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('result', 'invalid'); end if;
  select * into b from public.billing_purchases where claim_token_hash = p_token_hash for update;
  if not found then return jsonb_build_object('result', 'invalid'); end if;
  if b.user_id = p_user then return jsonb_build_object('result', 'already_yours'); end if;
  if b.user_id is not null or b.user_deleted_at is not null then return jsonb_build_object('result', 'owned_by_other_account'); end if;
  if b.status in ('refunded', 'disputed') then return jsonb_build_object('result', 'revoked'); end if;
  if b.status <> 'paid' then return jsonb_build_object('result', 'invalid'); end if;
  if b.claim_expires_at is null or b.claim_expires_at < now() then return jsonb_build_object('result', 'expired'); end if;
  return jsonb_build_object('result', case when public.bingr_billing_attach(b.id, p_user, 'stripe') then 'claimed' else 'invalid' end);
end $$;
-- Alle ongeclaimde aankopen met het e-mailadres van dit account koppelen, alleen als dat adres bevestigd is (geen
-- verloopdatum). Terug {claimed: n}.
create or replace function public.bingr_billing_claim_email(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare h text; r record; n int := 0;
begin
  select public.bingr_email_hash(u.email) into h from auth.users u
   where u.id = p_user and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null;
  if h is null then return jsonb_build_object('claimed', 0); end if;
  for r in select id from public.billing_purchases where user_id is null and user_deleted_at is null and status = 'paid'
             and claim_email_hash = h order by id for update loop
    if public.bingr_billing_attach(r.id, p_user, 'stripe') then n := n + 1; end if;
  end loop;
  return jsonb_build_object('claimed', n);
end $$;
-- Vanuit de webhook: is er al precies één bevestigd account met dit e-mailadres? Dan meteen koppelen. Terug {claimed: n}.
create or replace function public.bingr_billing_claim_hash(p_email_hash text) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare ids uuid[];
begin
  if coalesce(p_email_hash, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('claimed', 0); end if;
  select array_agg(u.id) into ids from auth.users u
   where u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null and public.bingr_email_hash(u.email) = p_email_hash;
  if coalesce(array_length(ids, 1), 0) <> 1 then return jsonb_build_object('claimed', 0); end if;
  return public.bingr_billing_claim_email(ids[1]);
end $$;
revoke all on function public.bingr_billing_claim(uuid, text) from public, anon, authenticated;
revoke all on function public.bingr_billing_claim_email(uuid) from public, anon, authenticated;
revoke all on function public.bingr_billing_claim_hash(text) from public, anon, authenticated;
grant execute on function public.bingr_billing_claim(uuid, text) to service_role;
grant execute on function public.bingr_billing_claim_email(uuid) to service_role;
grant execute on function public.bingr_billing_claim_hash(text) to service_role;
-- E-mailadres bevestigd (of gewijzigd en bevestigd): ongeclaimde aankopen met dat adres koppelen. Een fout hier mag het
-- bevestigen nooit breken.
create or replace function public.bingr_billing_claim_on_confirm() returns trigger
language plpgsql security definer set search_path = public, auth as $$
begin
  if new.email_confirmed_at is not null and (tg_op = 'INSERT' or old.email_confirmed_at is null or old.email is distinct from new.email) then
    begin perform public.bingr_billing_claim_email(new.id); exception when others then null; end;
  end if;
  return new;
end $$;
revoke all on function public.bingr_billing_claim_on_confirm() from public, anon, authenticated;
drop trigger if exists bingr_billing_claim_on_confirm on auth.users;
create trigger bingr_billing_claim_on_confirm after insert or update of email_confirmed_at, email on auth.users
  for each row execute function public.bingr_billing_claim_on_confirm();

-- Beheer: ongeclaimde aankopen (zonder e-mailadres, hash of token) en handmatig koppelen.
create or replace function public.bingr_admin_unclaimed(p_limit int default 50) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'total', (select count(*) from public.billing_purchases b where b.user_id is null and b.user_deleted_at is null and b.claimed_at is null and b.status = 'paid'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'provider', x.provider, 'created_at', x.created_at, 'paid_at', x.paid_at,
        'amount', x.amount, 'currency', x.currency, 'status', x.status, 'mode', case when x.stripe_session_id like 'cs\_live\_%' then 'live' else 'test' end,
        'claim_mailed', x.claim_notified_at is not null, 'token_valid', x.claim_expires_at > now(), 'has_email_hash', x.claim_email_hash is not null)
        order by x.paid_at desc) from (
      select * from public.billing_purchases b where b.user_id is null and b.user_deleted_at is null and b.claimed_at is null and b.status = 'paid'
       order by b.paid_at desc limit greatest(least(coalesce(p_limit, 50), 200), 1)) x), '[]'::jsonb))
$$;
-- Koppelt aankoop p_purchase_id aan account p_user_id (alleen een betaalde aankoop zonder account; geen verwijderd account).
-- Terug {ok, result: assigned | not_assignable | no_user}.
create or replace function public.bingr_admin_purchase_assign(p_purchase_id bigint, p_user_id uuid) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare v_by text;
begin
  if not exists (select 1 from auth.users where id = p_user_id) then return jsonb_build_object('ok', false, 'result', 'no_user'); end if;
  select case when provider = 'apple' then 'apple' else 'stripe' end into v_by from public.billing_purchases where id = p_purchase_id;
  if public.bingr_billing_attach(p_purchase_id, p_user_id, coalesce(v_by, 'stripe')) then
    return jsonb_build_object('ok', true, 'result', 'assigned');
  end if;
  return jsonb_build_object('ok', false, 'result', 'not_assignable');
end $$;
revoke all on function public.bingr_admin_unclaimed(int) from public, anon, authenticated;
revoke all on function public.bingr_admin_purchase_assign(bigint, uuid) from public, anon, authenticated;
grant execute on function public.bingr_admin_unclaimed(int) to service_role;
grant execute on function public.bingr_admin_purchase_assign(bigint, uuid) to service_role;
-- <<< unittest lifetime

-- ============================================================================================================
-- Build 181: Bingr Premium (abonnementen naast Lifetime). Contract in docs/ACCOUNT.md, "Build 181: Bingr Premium";
-- testgevallen in docs/build181_cases.json. Alles staat standaard uit (app_settings.premium.enabled = false).
--   account_plans: source 'subscription' + premium_until = spiegel van een actief abonnement (plan 'lifetime' = het volledige
--                  niveau). Lifetime-bescherming: een rij met source legacy/admin/purchase verandert nooit door een abonnement.
--   premium_subscriptions: één rij per abonnement (Stripe of Apple); premium_trials: één proef per account, ooit;
--   premium_payments: omzet van Stripe-abonnementen (Apple-omzet komt uit apple_sales_daily).
-- Alles alleen service role; geen e-mailadressen (alleen een hash voor het koppelen van gast-abonnementen).
-- >>> unittest premium
alter table public.account_plans drop constraint if exists account_plans_source_check;
alter table public.account_plans add constraint account_plans_source_check
  check (source is null or source in ('legacy', 'admin', 'purchase', 'subscription'));
alter table public.account_plans add column if not exists premium_until timestamptz;
alter table public.billing_purchases add column if not exists plan text not null default 'lifetime';
alter table public.billing_purchases drop constraint if exists billing_purchases_plan_check;
alter table public.billing_purchases add constraint billing_purchases_plan_check check (plan in ('lifetime', 'lifetime49'));

insert into public.app_settings (key, value) values
  ('premium', '{"enabled": false, "new_from_web": null, "new_from_apple": null, "existing_from": "2026-12-01T00:01:00+01:00", "trial_days": 3, "show_prices_web": false, "grace_days": 3, "prices": {"month": 499, "half": 1999, "year": 2999, "lifetime": 4999}, "stripe_prices": {"test": {}, "live": {}}, "stripe_portal": {"test": null, "live": null}, "test_users": []}'::jsonb)
on conflict (key) do nothing;

create table if not exists public.premium_subscriptions (
  id                            bigserial primary key,
  user_id                       uuid references auth.users(id) on delete set null,
  provider                      text not null check (provider in ('stripe', 'apple')),
  plan                          text not null check (plan in ('month', 'half', 'year')),
  status                        text not null check (status in ('incomplete', 'trialing', 'active', 'past_due', 'grace', 'canceled', 'expired', 'revoked')),
  will_renew                    boolean not null default false,
  started_at                    timestamptz,
  expires_at                    timestamptz,
  trial_until                   timestamptz,
  access_until                  timestamptz,
  canceled_at                   timestamptz,
  mode                          text check (mode is null or mode in ('test', 'live')),
  stripe_subscription_id        text unique check (stripe_subscription_id is null or stripe_subscription_id ~ '^sub_[A-Za-z0-9]+$'),
  stripe_customer_id            text check (stripe_customer_id is null or stripe_customer_id ~ '^cus_[A-Za-z0-9]+$'),
  stripe_price_id               text check (stripe_price_id is null or stripe_price_id ~ '^price_[A-Za-z0-9]+$'),
  apple_original_transaction_id text unique check (apple_original_transaction_id is null or apple_original_transaction_id ~ '^[0-9]{1,32}$'),
  apple_product_id              text check (apple_product_id is null or char_length(apple_product_id) <= 100),
  claim_token_hash              text unique check (claim_token_hash is null or claim_token_hash ~ '^[0-9a-f]{64}$'),
  claim_expires_at              timestamptz,
  claim_email_hash              text check (claim_email_hash is null or claim_email_hash ~ '^[0-9a-f]{64}$'),
  claim_notified_at             timestamptz,
  claimed_at                    timestamptz,
  user_deleted_at               timestamptz,
  created_at                    timestamptz not null default now(),
  updated_at                    timestamptz not null default now(),
  constraint premium_subscriptions_ref check ((provider = 'stripe' and stripe_subscription_id is not null) or (provider = 'apple' and apple_original_transaction_id is not null))
);
alter table public.premium_subscriptions enable row level security;
revoke all on public.premium_subscriptions from anon, authenticated;
create index if not exists premium_subscriptions_user_idx on public.premium_subscriptions (user_id, access_until desc);
create index if not exists premium_subscriptions_unclaimed_idx on public.premium_subscriptions (claim_email_hash) where user_id is null;
-- build 201: afgespeelde of omgekeerde Apple-berichten mogen een ingetrokken of verlopen abonnement niet terugzetten
-- (appleSubGuard in _shared/premium.ts): laatst geaccepteerde ondertekening en transactie, en het moment van intrekken.
alter table public.premium_subscriptions add column if not exists apple_signed_at timestamptz;
alter table public.premium_subscriptions add column if not exists apple_last_transaction_id text check (apple_last_transaction_id is null or apple_last_transaction_id ~ '^[0-9]{1,32}$');
alter table public.premium_subscriptions add column if not exists revoked_at timestamptz;
update public.premium_subscriptions set revoked_at = updated_at where status = 'revoked' and revoked_at is null;

create table if not exists public.premium_trials (
  user_id         uuid primary key references auth.users(id) on delete cascade,
  provider        text not null check (provider in ('stripe', 'apple')),
  subscription_id bigint references public.premium_subscriptions(id) on delete set null,
  started_at      timestamptz not null default now()
);
alter table public.premium_trials enable row level security;
revoke all on public.premium_trials from anon, authenticated;

-- build 201: proefregister dat NIET meeverwijdert met het account (premium_trials gaat mee met on delete cascade; daardoor kon
-- een proef herhaald worden met verwijderen en opnieuw aanmelden). Alleen hashes, geen e-mailadressen:
--   email_hash       = SHA-256 van het genormaliseerde adres (bingr_trial_email_hash: kleine letters, zonder +tag, Gmail zonder punten)
--   card_fingerprint = Stripe-vingerafdruk van de kaart (card.fingerprint), best effort uit de webhook
-- Een rij ontstaat alleen bij een daadwerkelijk gestarte proef (trigger op premium_trials en bingr_premium_trial_check), nooit
-- bij het aanmaken of verwijderen van een account. Bewaartermijn 24 maanden (bingr_premium_sweep).
create table if not exists public.premium_trial_register (
  id                     bigserial primary key,
  email_hash             text unique check (email_hash is null or email_hash ~ '^[0-9a-f]{64}$'),
  card_fingerprint       text check (card_fingerprint is null or char_length(card_fingerprint) <= 64),
  stripe_subscription_id text unique check (stripe_subscription_id is null or stripe_subscription_id ~ '^sub_[A-Za-z0-9]+$'),
  provider               text not null default 'stripe' check (provider in ('stripe', 'apple')),
  started_at             timestamptz not null default now()
);
alter table public.premium_trial_register enable row level security;
revoke all on public.premium_trial_register from anon, authenticated;
create index if not exists premium_trial_register_fp_idx on public.premium_trial_register (card_fingerprint) where card_fingerprint is not null;
create index if not exists premium_trial_register_started_idx on public.premium_trial_register (started_at);

create or replace function public.bingr_trial_email_hash(p_email text) returns text
language plpgsql immutable set search_path = '' as $$
declare e text := lower(btrim(coalesce(p_email, ''))); l text; d text;
begin
  if char_length(e) < 3 or position('@' in e) < 2 then return null; end if;
  l := split_part(e, '@', 1);
  d := substr(e, char_length(l) + 2);
  l := split_part(l, '+', 1);
  if d in ('gmail.com', 'googlemail.com') then l := replace(l, '.', ''); d := 'gmail.com'; end if;
  if l = '' or d = '' then return null; end if;
  return encode(sha256(convert_to(l || '@' || d, 'UTF8')), 'hex');
end $$;

-- Trigger: een gestarte proef (rij in premium_trials) komt ook in het register (blijft na het verwijderen van het account).
create or replace function public.bingr_premium_trial_register_trg() returns trigger
language plpgsql security definer set search_path = public, auth as $$
declare em text; h text; sid text;
begin
  select u.email into em from auth.users u where u.id = new.user_id;
  h := public.bingr_trial_email_hash(em);
  if h is null then return new; end if;
  select s.stripe_subscription_id into sid from public.premium_subscriptions s where s.id = new.subscription_id;
  insert into public.premium_trial_register (email_hash, stripe_subscription_id, provider, started_at)
  values (h, sid, new.provider, new.started_at) on conflict do nothing;
  return new;
exception when others then
  return new;   -- het register mag het starten van een proef nooit breken
end $$;
revoke all on function public.bingr_premium_trial_register_trg() from public, anon, authenticated;
drop trigger if exists bingr_premium_trial_register on public.premium_trials;
create trigger bingr_premium_trial_register after insert on public.premium_trials
  for each row execute function public.bingr_premium_trial_register_trg();
-- bestaande proeven eenmalig in het register (herhaalbaar)
insert into public.premium_trial_register (email_hash, stripe_subscription_id, provider, started_at)
select public.bingr_trial_email_hash(u.email), s.stripe_subscription_id, t.provider, t.started_at
  from public.premium_trials t join auth.users u on u.id = t.user_id left join public.premium_subscriptions s on s.id = t.subscription_id
 where public.bingr_trial_email_hash(u.email) is not null
on conflict do nothing;

-- Heeft dit account (of een eerder account met hetzelfde adres) al een proef gehad? Voor trial_eligible (premiumInfo).
create or replace function public.bingr_premium_trial_seen(p_user uuid) returns boolean
language plpgsql stable security definer set search_path = public, auth as $$
declare h text;
begin
  select public.bingr_trial_email_hash(u.email) into h from auth.users u where u.id = p_user;
  return h is not null and exists (select 1 from public.premium_trial_register r where r.email_hash = h);
end $$;
revoke all on function public.bingr_premium_trial_seen(uuid) from public, anon, authenticated;
grant execute on function public.bingr_premium_trial_seen(uuid) to service_role;

-- Webhook: een Stripe-abonnement met proef. Terug 'new' (geregistreerd), 'same' (dit abonnement stond er al) of 'repeat' (het
-- e-mailadres of de kaart had al een proef: de aanroeper zegt dit abonnement op en geeft geen proef). p_email alleen voor
-- gasten (zonder account); anders komt het adres uit het account. Er wordt niets geregistreerd bij 'repeat'.
create or replace function public.bingr_premium_trial_check(p_user uuid, p_email text, p_fingerprint text, p_stripe_sub text) returns text
language plpgsql security definer set search_path = public, auth as $$
declare h text; fp text; em text := p_email; r record;
begin
  if coalesce(p_stripe_sub, '') !~ '^sub_[A-Za-z0-9]+$' then return 'invalid'; end if;
  if em is null and p_user is not null then select u.email into em from auth.users u where u.id = p_user; end if;
  h := public.bingr_trial_email_hash(em);
  fp := nullif(left(coalesce(p_fingerprint, ''), 64), '');
  select * into r from public.premium_trial_register where stripe_subscription_id = p_stripe_sub for update;
  if found then
    -- dit abonnement is al geregistreerd: aanvullen wat ontbreekt; botst dat met een ander, dan is het een herhaling
    if r.email_hash is null and h is not null then
      if exists (select 1 from public.premium_trial_register x where x.email_hash = h) then return 'repeat'; end if;
      update public.premium_trial_register set email_hash = h where id = r.id;
      r.email_hash := h;
    end if;
    if r.card_fingerprint is null and fp is not null then
      if exists (select 1 from public.premium_trial_register x where x.card_fingerprint = fp and x.id <> r.id and x.email_hash is distinct from r.email_hash) then return 'repeat'; end if;
      update public.premium_trial_register set card_fingerprint = fp where id = r.id;
    end if;
    return 'same';
  end if;
  -- dezelfde proef, al bij dit account vastgelegd (premium_trials -> dit abonnement; trigger zonder abonnements-id)
  if p_user is not null and exists (select 1 from public.premium_trials t join public.premium_subscriptions s on s.id = t.subscription_id
                                     where t.user_id = p_user and s.stripe_subscription_id = p_stripe_sub) then
    update public.premium_trial_register set stripe_subscription_id = p_stripe_sub, card_fingerprint = coalesce(card_fingerprint, fp)
     where email_hash = h and stripe_subscription_id is null;
    return 'same';
  end if;
  if h is not null and exists (select 1 from public.premium_trial_register x where x.email_hash = h) then return 'repeat'; end if;
  if fp is not null and exists (select 1 from public.premium_trial_register x where x.card_fingerprint = fp) then return 'repeat'; end if;
  insert into public.premium_trial_register (email_hash, card_fingerprint, stripe_subscription_id, provider) values (h, fp, p_stripe_sub, 'stripe');
  return 'new';
end $$;
revoke all on function public.bingr_premium_trial_check(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.bingr_premium_trial_check(uuid, text, text, text) to service_role;

create table if not exists public.premium_payments (
  id              text primary key check (id ~ '^in_[A-Za-z0-9]+$'),
  subscription_id bigint references public.premium_subscriptions(id) on delete set null,
  user_id         uuid references auth.users(id) on delete set null,
  plan            text check (plan is null or plan in ('month', 'half', 'year')),
  amount          int not null check (amount >= 0),
  currency        text not null default 'eur',
  tax_amount      int,
  fee             int,
  net_amount      int,
  payment_intent  text check (payment_intent is null or payment_intent ~ '^pi_[A-Za-z0-9]+$'),
  charge_id       text,
  billing_reason  text,
  mode            text check (mode is null or mode in ('test', 'live')),
  paid_at         timestamptz not null default now(),
  refunded_amount int not null default 0,
  refunded_at     timestamptz
);
alter table public.premium_payments enable row level security;
revoke all on public.premium_payments from anon, authenticated;
create index if not exists premium_payments_pi_idx on public.premium_payments (payment_intent);
create index if not exists premium_payments_paid_idx on public.premium_payments (paid_at);

-- Build 193: sandbox. Een Apple-aankoop in de sandbox (TestFlight, App Review) is geen betaling. account_plans.sandbox
-- merkt een account waarvan de toegang uit de sandbox komt (voor het filter en de teller in het beheer); sandbox_at = sinds
-- wanneer. Een gekochte Lifetime MET premium_until is een TIJDELIJKE sandbox-Lifetime (3 dagen vanaf de eerste
-- sandbox-aankoop van het account, functie billing); zonder premium_until is hij blijvend (testaccounts, en de aankopen
-- van vóór build 193, die alleen gemerkt zijn). De trigger bewaakt dat: alleen een rij "gekocht bij Apple, notitie Apple
-- sandbox …" kan premium_until houden en krijgt de vlag; elke andere aankoop, gift of beheerwijziging is blijvend en
-- zonder vlag. Bij een abonnement zet de spiegel de vlag (alleen een abonnement in testmodus actief).
alter table public.account_plans add column if not exists sandbox boolean not null default false;
alter table public.account_plans add column if not exists sandbox_at timestamptz;
-- Build 204: sandbox_until = einde van de tijdelijke sandbox-toegang (blijft staan als premium_until bij het verlopen wordt gewist);
-- de klok van 48 uur zonder plan (bingr_no_plan_since) begint daarna.
alter table public.account_plans add column if not exists sandbox_until timestamptz;
create index if not exists account_plans_sandbox_idx on public.account_plans (user_id) where sandbox;
create or replace function public.bingr_account_plans_sandbox() returns trigger
language plpgsql as $$
begin
  if new.plan = 'lifetime' and new.source = 'purchase' then
    if new.granted_by = 'apple' and new.note like 'Apple sandbox%' then
      new.sandbox := true;
    else
      new.sandbox := false;
      new.premium_until := null;
    end if;
  elsif new.plan = 'lifetime' and (new.source is null or new.source in ('legacy', 'admin')) then
    -- Lifetime uit het beheer of cadeau: nooit tijdelijk, nooit sandbox
    new.sandbox := false;
    new.premium_until := null;
  end if;
  if new.sandbox and new.sandbox_at is null then new.sandbox_at := now(); end if;
  if new.sandbox and new.premium_until is not null then
    new.sandbox_until := greatest(coalesce(new.sandbox_until, new.premium_until), new.premium_until);
  end if;
  return new;
end $$;
drop trigger if exists bingr_account_plans_sandbox on public.account_plans;
create trigger bingr_account_plans_sandbox before insert or update on public.account_plans
  for each row execute function public.bingr_account_plans_sandbox();
-- Eenmalig merken (herhaalbaar): bestaande sandbox-Lifetimes en accounts met alleen een testabonnement. Niets wordt
-- ingetrokken of tijdelijk gemaakt; dat doet het beheer.
update public.account_plans p set sandbox = true, sandbox_at = coalesce(p.sandbox_at, p.created_at)
 where not p.sandbox and p.plan = 'lifetime' and p.source = 'purchase' and p.granted_by = 'apple' and p.note like 'Apple sandbox%';
update public.account_plans p set sandbox = true, sandbox_at = coalesce(p.sandbox_at, p.created_at)
 where not p.sandbox and p.plan = 'lifetime' and p.source = 'subscription'
   and exists (select 1 from public.premium_subscriptions s where s.user_id = p.user_id and s.mode = 'test' and s.access_until > now())
   and not exists (select 1 from public.premium_subscriptions s where s.user_id = p.user_id and s.mode is distinct from 'test' and s.access_until > now());
-- Build 204: het einde van lopende sandbox-toegang onthouden (herhaalbaar)
update public.account_plans set sandbox_until = premium_until where sandbox and premium_until is not null and sandbox_until is null;

-- Spiegel van het beste actieve abonnement in account_plans. Terug: upsert | delete | update | keep | no_user.
-- Build 193: een tijdelijke sandbox-Lifetime (gekocht, met premium_until) is geen beschermde Lifetime: een abonnement gaat
-- eroverheen, en na premium_until wordt de rij Gratis (de vlag sandbox blijft staan, de rij wordt dan niet gewist).
create or replace function public.bingr_premium_mirror(p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare u timestamptz; r record; has_row boolean; temp boolean; sb boolean;
begin
  if p_user is null then return 'no_user'; end if;
  select max(access_until) into u from public.premium_subscriptions where user_id = p_user and access_until > now();
  select * into r from public.account_plans where user_id = p_user for update;
  has_row := found;
  temp := has_row and r.plan = 'lifetime' and r.source = 'purchase' and r.premium_until is not null;
  -- Lifetime-bescherming: legacy, admin, purchase (en elke andere Lifetime zonder abonnement) blijven altijd
  if has_row and r.plan = 'lifetime' and r.source is distinct from 'subscription' and not temp then return 'keep'; end if;
  if u is not null then
    -- sandbox = er loopt alleen een abonnement in testmodus (geen echt abonnement)
    sb := exists (select 1 from public.premium_subscriptions where user_id = p_user and access_until > now() and mode = 'test')
      and not exists (select 1 from public.premium_subscriptions where user_id = p_user and access_until > now() and mode is distinct from 'test');
    insert into public.account_plans (user_id, plan, source, granted_by, premium_until, note, updated_at, sandbox, sandbox_at)
    values (p_user, 'lifetime', 'subscription', 'premium', u, 'Bingr Premium (abonnement)', now(), sb, case when sb then now() end)
    on conflict (user_id) do update set plan = 'lifetime', source = 'subscription', granted_by = 'premium', premium_until = excluded.premium_until,
      note = excluded.note, updated_at = now(), sandbox = excluded.sandbox,
      sandbox_at = case when excluded.sandbox then coalesce(public.account_plans.sandbox_at, now()) else public.account_plans.sandbox_at end
     where public.account_plans.plan <> 'lifetime' or public.account_plans.source = 'subscription'
        or (public.account_plans.source = 'purchase' and public.account_plans.premium_until is not null);
    return 'upsert';
  end if;
  if temp then
    if r.premium_until > now() then return 'keep'; end if;
    update public.account_plans set plan = 'free', source = null, premium_until = null, updated_at = now()
     where user_id = p_user and source = 'purchase' and premium_until is not null;
    return 'update';
  end if;
  if not has_row or r.source is distinct from 'subscription' then return 'keep'; end if;
  if r.max_streams is null and r.max_devices is null and not r.sandbox then
    delete from public.account_plans where user_id = p_user and source = 'subscription';
    return 'delete';
  end if;
  update public.account_plans set plan = 'free', source = null, premium_until = null, granted_by = 'premium', updated_at = now()
   where user_id = p_user and source = 'subscription';
  return 'update';
end $$;
-- Verlopen spiegels opruimen (pg_cron bingr-premium-sweep, elk uur). Terug {expired: n}.
-- Build 193: ook verlopen tijdelijke sandbox-Lifetimes (gekocht, premium_until voorbij).
create or replace function public.bingr_premium_sweep() returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select user_id from public.account_plans
            where (source = 'subscription' and (premium_until is null or premium_until <= now()))
               or (source = 'purchase' and plan = 'lifetime' and premium_until is not null and premium_until <= now()) loop
    if public.bingr_premium_mirror(r.user_id) in ('delete', 'update') then n := n + 1; end if;
  end loop;
  -- build 201: het proefregister (alleen hashes) bewaren we 24 maanden
  delete from public.premium_trial_register where started_at < now() - interval '24 months';
  return jsonb_build_object('expired', n);
end $$;

-- Instellingen lezen (null) en schrijven (beheer). Samenvoegen; prices/stripe_prices/stripe_portal per sleutel. Fout =
-- exception 22023 'bad_premium_settings', dan verandert er niets. Onbekende sleutels worden genegeerd.
create or replace function public.bingr_admin_premium_settings(p_premium jsonb default null) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare cur jsonb; v jsonb; k text; m text; x jsonb; t timestamptz;
  keys text[] := array['enabled', 'new_from_web', 'new_from_apple', 'existing_from', 'trial_days', 'show_prices_web', 'grace_days',
                       'prices', 'stripe_prices', 'stripe_portal', 'test_users'];
begin
  select value into cur from public.app_settings where key = 'premium';
  cur := coalesce(cur, '{}'::jsonb);
  if p_premium is null then return cur; end if;
  if jsonb_typeof(p_premium) <> 'object' then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  v := cur;
  foreach k in array keys loop
    if not (p_premium ? k) then continue; end if;
    x := p_premium -> k;
    if k in ('prices', 'stripe_portal') then
      if jsonb_typeof(x) <> 'object' then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
      v := jsonb_set(v, array[k], coalesce(v -> k, '{}'::jsonb) || x);
    elsif k = 'stripe_prices' then
      if jsonb_typeof(x) <> 'object' then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
      foreach m in array array['test', 'live'] loop
        if x ? m then
          if jsonb_typeof(x -> m) <> 'object' then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
          v := jsonb_set(v, array['stripe_prices', m], coalesce(v #> array['stripe_prices', m], '{}'::jsonb) || jsonb_strip_nulls(x -> m), true);
        end if;
      end loop;
    else
      v := jsonb_set(v, array[k], x, true);
    end if;
  end loop;
  -- controles
  if jsonb_typeof(v -> 'enabled') <> 'boolean' or jsonb_typeof(v -> 'show_prices_web') <> 'boolean' then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  foreach k in array array['new_from_web', 'new_from_apple', 'existing_from'] loop
    if jsonb_typeof(v -> k) not in ('null', 'string') then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
    -- build 201: een tijd zonder tijdzone zou als UTC gelezen worden (een uur of twee verschil met Amsterdam); een tijd die nu
    -- wordt meegegeven moet dus een expliciete offset hebben (Z of +01:00). Alleen voor wat in deze aanroep staat.
    if p_premium ? k and jsonb_typeof(p_premium -> k) = 'string'
       and (p_premium ->> k) !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2}([.,][0-9]+)?)? ?(Z|[+-][0-9]{2}(:?[0-9]{2})?)$' then
      raise exception 'bad_premium_settings' using errcode = '22023'; end if;
    if jsonb_typeof(v -> k) = 'string' then
      begin t := (v ->> k)::timestamptz; exception when others then raise exception 'bad_premium_settings' using errcode = '22023'; end;
      if char_length(v ->> k) > 40 then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
    end if;
  end loop;
  if (v -> 'enabled') = 'true'::jsonb and jsonb_typeof(v -> 'existing_from') <> 'string' then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  if jsonb_typeof(v -> 'trial_days') <> 'number' or (v ->> 'trial_days') !~ '^[0-9]+$' or (v ->> 'trial_days')::int > 14 then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  if jsonb_typeof(v -> 'grace_days') <> 'number' or (v ->> 'grace_days') !~ '^[0-9]+$' or (v ->> 'grace_days')::int > 16 then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  foreach k in array array['month', 'half', 'year', 'lifetime'] loop
    if jsonb_typeof(v #> array['prices', k]) <> 'number' or (v #>> array['prices', k]) !~ '^[0-9]+$'
       or (v #>> array['prices', k])::int not between 99 and 99999 then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  end loop;
  if (v #>> '{prices,lifetime}')::int <= (v #>> '{prices,year}')::int then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  foreach m in array array['test', 'live'] loop
    for k, x in select * from jsonb_each(coalesce(v #> array['stripe_prices', m], '{}'::jsonb)) loop
      if k not in ('month', 'half', 'year', 'lifetime') or jsonb_typeof(x) <> 'string' or (x #>> '{}') !~ '^price_[A-Za-z0-9]+$' then
        raise exception 'bad_premium_settings' using errcode = '22023'; end if;
    end loop;
    x := v #> array['stripe_portal', m];
    if x is not null and jsonb_typeof(x) <> 'null' and (jsonb_typeof(x) <> 'string' or (x #>> '{}') !~ '^bpc_[A-Za-z0-9]+$') then
      raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  end loop;
  if jsonb_typeof(v -> 'test_users') <> 'array' or jsonb_array_length(v -> 'test_users') > 10 then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(v -> 'test_users') loop
    if jsonb_typeof(x) <> 'string' or (x #>> '{}') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or not exists (select 1 from auth.users u where u.id = (x #>> '{}')::uuid) then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  end loop;
  insert into public.app_settings (key, value, updated_at) values ('premium', v, now())
  on conflict (key) do update set value = excluded.value, updated_at = now();
  return v;
end $$;

-- "Test met mijn account": account in test_users zetten of eruit halen. Terug de nieuwe test_users.
create or replace function public.bingr_admin_premium_test(p_user uuid, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare cur jsonb; lst jsonb;
begin
  if p_user is null or not exists (select 1 from auth.users where id = p_user) then raise exception 'bad_premium_settings' using errcode = '22023'; end if;
  select coalesce(value -> 'test_users', '[]'::jsonb) into cur from public.app_settings where key = 'premium';
  select coalesce(jsonb_agg(e), '[]'::jsonb) into lst from jsonb_array_elements_text(coalesce(cur, '[]'::jsonb)) e where e::uuid <> p_user;
  if p_on then lst := lst || to_jsonb(p_user::text); end if;
  perform public.bingr_admin_premium_settings(jsonb_build_object('test_users', lst));
  return lst;
end $$;

-- Gast-abonnement koppelen (intern): alleen een rij zonder account; daarna proef en spiegel. Al Lifetime = niet koppelen.
create or replace function public.bingr_premium_attach(p_sub bigint, p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare s record;
begin
  -- build 193: een tijdelijke sandbox-Lifetime (gekocht, met premium_until) houdt een echt abonnement niet tegen
  if exists (select 1 from public.account_plans p where p.user_id = p_user and p.plan = 'lifetime' and p.source is distinct from 'subscription'
              and not (p.source = 'purchase' and p.premium_until is not null)) then
    return 'already_lifetime';
  end if;
  update public.premium_subscriptions set user_id = p_user, claimed_at = now(), updated_at = now()
   where id = p_sub and user_id is null and user_deleted_at is null returning id, provider, trial_until into s;
  if not found then return 'invalid'; end if;
  if s.trial_until is not null then
    insert into public.premium_trials (user_id, provider, subscription_id) values (p_user, s.provider, s.id) on conflict (user_id) do nothing;
  end if;
  perform public.bingr_premium_mirror(p_user);
  return 'claimed';
end $$;
-- Claimtoken (billing claim): {result: claimed | already_yours | owned_by_other_account | expired | invalid | already_lifetime}.
create or replace function public.bingr_premium_claim(p_user uuid, p_token_hash text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s record;
begin
  if p_user is null or coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('result', 'invalid'); end if;
  select * into s from public.premium_subscriptions where claim_token_hash = p_token_hash for update;
  if not found then return jsonb_build_object('result', 'invalid'); end if;
  if s.user_id = p_user then return jsonb_build_object('result', 'already_yours'); end if;
  if s.user_id is not null or s.user_deleted_at is not null then return jsonb_build_object('result', 'owned_by_other_account'); end if;
  if s.claim_expires_at is null or s.claim_expires_at < now() then return jsonb_build_object('result', 'expired'); end if;
  return jsonb_build_object('result', public.bingr_premium_attach(s.id, p_user));
end $$;
-- Alle ongeclaimde gast-abonnementen met het bevestigde e-mailadres van dit account koppelen. Terug {claimed: n}.
create or replace function public.bingr_premium_claim_email(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare h text; r record; n int := 0;
begin
  select public.bingr_email_hash(u.email) into h from auth.users u
   where u.id = p_user and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null;
  if h is null then return jsonb_build_object('claimed', 0); end if;
  for r in select id from public.premium_subscriptions where user_id is null and user_deleted_at is null and claim_email_hash = h order by id for update loop
    if public.bingr_premium_attach(r.id, p_user) = 'claimed' then n := n + 1; end if;
  end loop;
  return jsonb_build_object('claimed', n);
end $$;
-- Vanuit de webhook: precies één bevestigd account met dit adres? Dan meteen koppelen.
create or replace function public.bingr_premium_claim_hash(p_email_hash text) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare ids uuid[];
begin
  if coalesce(p_email_hash, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('claimed', 0); end if;
  select array_agg(u.id) into ids from auth.users u
   where u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null and public.bingr_email_hash(u.email) = p_email_hash;
  if coalesce(array_length(ids, 1), 0) <> 1 then return jsonb_build_object('claimed', 0); end if;
  return public.bingr_premium_claim_email(ids[1]);
end $$;

-- build 201: de oude Lifetime van € 4,99 (billing_purchases.plan 'lifetime') van een gastaankoop wordt niet meer aan een account
-- gekoppeld als de aankoop van NA de Premium-overgang voor web en Android is (premium.enabled en nu >= new_from_web <= paid_at):
-- zo landt een gast-Lifetime van € 4,99 die na de overgang is gekocht, nooit op een (nieuw) account. Een aankoop van vóór de
-- overgang blijft geldig en claimbaar, ook door een account dat pas daarna is aangemaakt ("eerst betalen, dan het account").
-- De Premium-Lifetime (plan lifetime49) en elke andere aankoop vallen hier niet onder. Handmatig koppelen in het beheer
-- (bingr_admin_purchase_assign) blijft altijd mogelijk.
create or replace function public.bingr_billing_legacy_closed(p_purchase bigint) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare b record; st jsonb; nf timestamptz;
begin
  select plan, coalesce(paid_at, created_at) as paid_when into b from public.billing_purchases where id = p_purchase;
  if not found or b.plan is distinct from 'lifetime' then return false; end if;
  select value into st from public.app_settings where key = 'premium';
  if st is null or st -> 'enabled' is distinct from 'true'::jsonb or jsonb_typeof(st -> 'new_from_web') <> 'string' then return false; end if;
  begin nf := (st ->> 'new_from_web')::timestamptz; exception when others then return false; end;
  return now() >= nf and b.paid_when >= nf;
end $$;
revoke all on function public.bingr_billing_legacy_closed(bigint) from public, anon, authenticated;
grant execute on function public.bingr_billing_legacy_closed(bigint) to service_role;
create or replace function public.bingr_billing_claim(p_user uuid, p_token_hash text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if p_user is null or coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('result', 'invalid'); end if;
  select * into b from public.billing_purchases where claim_token_hash = p_token_hash for update;
  if not found then return jsonb_build_object('result', 'invalid'); end if;
  if b.user_id = p_user then return jsonb_build_object('result', 'already_yours'); end if;
  if b.user_id is not null or b.user_deleted_at is not null then return jsonb_build_object('result', 'owned_by_other_account'); end if;
  if b.status in ('refunded', 'disputed') then return jsonb_build_object('result', 'revoked'); end if;
  if b.status <> 'paid' then return jsonb_build_object('result', 'invalid'); end if;
  if b.claim_expires_at is null or b.claim_expires_at < now() then return jsonb_build_object('result', 'expired'); end if;
  if public.bingr_billing_legacy_closed(b.id) then return jsonb_build_object('result', 'legacy_closed'); end if;
  return jsonb_build_object('result', case when public.bingr_billing_attach(b.id, p_user, 'stripe') then 'claimed' else 'invalid' end);
end $$;
create or replace function public.bingr_billing_claim_email(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare h text; r record; n int := 0;
begin
  select public.bingr_email_hash(u.email) into h from auth.users u
   where u.id = p_user and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null;
  if h is null then return jsonb_build_object('claimed', 0); end if;
  for r in select id from public.billing_purchases where user_id is null and user_deleted_at is null and status = 'paid'
             and claim_email_hash = h order by id for update loop
    if public.bingr_billing_legacy_closed(r.id) then continue; end if;
    if public.bingr_billing_attach(r.id, p_user, 'stripe') then n := n + 1; end if;
  end loop;
  return jsonb_build_object('claimed', n);
end $$;
revoke all on function public.bingr_billing_claim(uuid, text) from public, anon, authenticated;
revoke all on function public.bingr_billing_claim_email(uuid) from public, anon, authenticated;
grant execute on function public.bingr_billing_claim(uuid, text) to service_role;
grant execute on function public.bingr_billing_claim_email(uuid) to service_role;

-- Beheer: alleen totalen (geen accounts). Per provider en plan, MRR (proeven tellen niet), Lifetime € 49,99 en omzet.
create or replace function public.bingr_admin_premium_stats() returns jsonb
language sql stable security definer set search_path = public as $$
  with s as (select * from public.premium_subscriptions where user_id is not null or claim_token_hash is not null),
  live as (select * from s where access_until > now()),
  pr as (select coalesce((value -> 'prices'), '{}'::jsonb) p from public.app_settings where key = 'premium')
  select jsonb_build_object(
    'settings_enabled', coalesce((select value -> 'enabled' from public.app_settings where key = 'premium'), 'false'::jsonb),
    'active', (select count(*) from live where status in ('active', 'canceled', 'past_due', 'grace')),
    'trialing', (select count(*) from live where status = 'trialing'),
    'canceled', (select count(*) from live where status = 'canceled' or (status = 'trialing' and not will_renew)),
    'past_due', (select count(*) from live where status in ('past_due', 'grace')),
    'expired_30d', (select count(*) from s where status in ('expired', 'revoked') and updated_at > now() - interval '30 days'),
    'trials_started', (select count(*) from public.premium_trials),
    'trials_converted', (select count(*) from public.premium_trials t where exists (
        select 1 from s where s.user_id = t.user_id and s.status in ('active', 'canceled', 'past_due', 'grace') and s.access_until > now())
      or exists (select 1 from public.premium_payments p where p.user_id = t.user_id)),
    'unclaimed', (select count(*) from public.premium_subscriptions where user_id is null and user_deleted_at is null and access_until > now()),
    'mrr_cents', (select coalesce(round(sum(case l.plan when 'month' then (pr.p ->> 'month')::numeric when 'half' then (pr.p ->> 'half')::numeric / 6
                                                       else (pr.p ->> 'year')::numeric / 12 end)), 0)::int
                  from live l, pr where l.status in ('active', 'canceled', 'past_due', 'grace')),
    'by', coalesce((select jsonb_agg(jsonb_build_object('provider', x.provider, 'plan', x.plan, 'active', x.a, 'trialing', x.t, 'canceled', x.c, 'mrr_cents', x.mrr) order by x.provider, x.plan)
             from (select l.provider, l.plan,
                          count(*) filter (where l.status in ('active', 'canceled', 'past_due', 'grace')) a,
                          count(*) filter (where l.status = 'trialing') t,
                          count(*) filter (where l.status = 'canceled') c,
                          coalesce(round(sum(case when l.status = 'trialing' then 0 when l.plan = 'month' then (pr.p ->> 'month')::numeric
                                                  when l.plan = 'half' then (pr.p ->> 'half')::numeric / 6 else (pr.p ->> 'year')::numeric / 12 end)), 0)::int mrr
                     from live l, pr group by 1, 2) x), '[]'::jsonb),
    'lifetime49', jsonb_build_object('count', (select count(*) from public.billing_purchases where plan = 'lifetime49' and status = 'paid'),
                                     'gross', (select coalesce(sum(amount), 0) from public.billing_purchases where plan = 'lifetime49' and status = 'paid')),
    'stripe_revenue', jsonb_build_object(
      'live', (select jsonb_build_object('count', count(*), 'gross', coalesce(sum(amount), 0), 'refunded', coalesce(sum(refunded_amount), 0),
                                          'fee', coalesce(sum(fee), 0), 'tax', coalesce(sum(tax_amount), 0)) from public.premium_payments where mode = 'live'),
      'test', (select jsonb_build_object('count', count(*), 'gross', coalesce(sum(amount), 0), 'refunded', coalesce(sum(refunded_amount), 0),
                                          'fee', coalesce(sum(fee), 0), 'tax', coalesce(sum(tax_amount), 0)) from public.premium_payments where mode = 'test')),
    'monthly', coalesce((select jsonb_agg(jsonb_build_object('month', m.mon, 'mode', m.mode, 'count', m.n, 'gross', m.g, 'refunded', m.r) order by m.mon, m.mode)
               from (select to_char(date_trunc('month', paid_at at time zone 'Europe/Amsterdam'), 'YYYY-MM') mon, mode, count(*) n,
                            sum(amount) g, sum(refunded_amount) r
                       from public.premium_payments where paid_at > now() - interval '13 months' group by 1, 2) m), '[]'::jsonb),
    'test_users', (select coalesce(jsonb_array_length(value -> 'test_users'), 0) from public.app_settings where key = 'premium'))
$$;

revoke all on function public.bingr_premium_mirror(uuid) from public, anon, authenticated;
revoke all on function public.bingr_premium_sweep() from public, anon, authenticated;
revoke all on function public.bingr_admin_premium_settings(jsonb) from public, anon, authenticated;
revoke all on function public.bingr_admin_premium_test(uuid, boolean) from public, anon, authenticated;
revoke all on function public.bingr_premium_attach(bigint, uuid) from public, anon, authenticated, service_role;
revoke all on function public.bingr_premium_claim(uuid, text) from public, anon, authenticated;
revoke all on function public.bingr_premium_claim_email(uuid) from public, anon, authenticated;
revoke all on function public.bingr_premium_claim_hash(text) from public, anon, authenticated;
revoke all on function public.bingr_admin_premium_stats() from public, anon, authenticated;
grant execute on function public.bingr_premium_mirror(uuid) to service_role;
grant execute on function public.bingr_premium_sweep() to service_role;
grant execute on function public.bingr_admin_premium_settings(jsonb) to service_role;
grant execute on function public.bingr_admin_premium_test(uuid, boolean) to service_role;
grant execute on function public.bingr_premium_claim(uuid, text) to service_role;
grant execute on function public.bingr_premium_claim_email(uuid) to service_role;
grant execute on function public.bingr_premium_claim_hash(text) to service_role;
grant execute on function public.bingr_admin_premium_stats() to service_role;

-- Build 193: tellingen voor de tab Betalingen in het beheer (alleen aantallen). lifetime_accounts = blijvende
-- sandbox-Lifetimes van accounts die geen testaccount zijn (premium.test_users); temporary = lopende tijdelijke
-- sandbox-Lifetimes; active_7d = lifetime_accounts met een apparaat dat de laatste 7 dagen gezien is.
create or replace function public.bingr_admin_sandbox_stats() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t jsonb; n int := 0; a int := 0; tmp int := 0;
begin
  select coalesce(value -> 'test_users', '[]'::jsonb) into t from public.app_settings where key = 'premium';
  t := coalesce(t, '[]'::jsonb);
  select count(*) into n from public.account_plans p
   where p.sandbox and p.plan = 'lifetime' and p.source = 'purchase' and p.premium_until is null and not (t ? p.user_id::text);
  select count(*) into tmp from public.account_plans p
   where p.sandbox and p.plan = 'lifetime' and p.source = 'purchase' and p.premium_until > now();
  if to_regclass('public.account_devices') is not null then
    execute $q$select count(*) from public.account_plans p
      where p.sandbox and p.plan = 'lifetime' and p.source = 'purchase' and p.premium_until is null and not ($1 ? p.user_id::text)
        and exists (select 1 from public.account_devices d where d.user_id = p.user_id and d.last_seen_at > now() - interval '7 days')$q$
      into a using t;
  end if;
  return jsonb_build_object('lifetime_accounts', n, 'active_7d', a, 'temporary', tmp);
end $$;
revoke all on function public.bingr_admin_sandbox_stats() from public, anon, authenticated;
grant execute on function public.bingr_admin_sandbox_stats() to service_role;

-- Build 197 (beheer): heeft dit account een plan nodig? Zelfde regel als `premiumView` in _shared/premium.ts:
--   required = groep aan (hoofdschakelaar aan, new_from_<groep> voorbij, of testaccount) EN (account aangemaakt op of na
--   new_from_<groep>, of testaccount, of nu >= existing_from). De platformgroep van een account volgt uit zijn apparaten
--   (account_devices.platform): apple (iPhone, iPad, Mac, Apple TV) of other (Android, web, Windows, onbekend); zonder apparaat
--   telt other (zoals paidGroup(null) in de server). Een account met apparaten in beide groepen heeft een plan nodig zodra het
--   in een van beide groepen verplicht is. free_until: einde van de gratis toegang (existing_from) voor een oud account in een
--   groep die meedoet, anders null. Alleen beheer (service role); de test staat in supabase/tests/premium_test.sql.
create or replace function public.bingr_admin_plan_required(p_user uuid) returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare v jsonb; en boolean; test boolean; ex timestamptz; created timestamptz; g text; groups text[]; nf timestamptz; grp_on boolean;
        any_on boolean := false; req boolean := false;
begin
  select value into v from public.app_settings where key = 'premium';
  v := coalesce(v, '{}'::jsonb);
  en := coalesce(v -> 'enabled' = 'true'::jsonb, false);
  test := coalesce((v -> 'test_users') ? lower(p_user::text), false);
  if not en and not test then return jsonb_build_object('required', false, 'free_until', null); end if;
  ex := case when v ? 'existing_from' then nullif(v ->> 'existing_from', '')::timestamptz else '2026-12-01T00:01:00+01:00'::timestamptz end;
  select u.created_at into created from auth.users u where u.id = p_user;
  select coalesce(array_agg(distinct case when lower(btrim(coalesce(d.platform, ''))) ~ '^(iphone|ios|ipad|ipados|apple ?tv|tvos|mac|macos|mac catalyst)$'
      then 'apple' else 'other' end), '{}') into groups from public.account_devices d where d.user_id = p_user;
  if cardinality(groups) = 0 then groups := array['other']; end if;
  foreach g in array groups loop
    nf := nullif(v ->> case when g = 'apple' then 'new_from_apple' else 'new_from_web' end, '')::timestamptz;
    grp_on := test or (en and nf is not null and now() >= nf);
    if grp_on then
      any_on := true;
      if test or (created is not null and created >= nf) or (ex is not null and now() >= ex) then req := true; end if;
    end if;
  end loop;
  return jsonb_build_object('required', req, 'free_until', case when any_on and not req then ex end);
end $$;
revoke all on function public.bingr_admin_plan_required(uuid) from public, anon, authenticated;
grant execute on function public.bingr_admin_plan_required(uuid) to service_role;

-- Build 194 (beheer): wat een account precies heeft, voor de kolom Abonnement bij Gebruikers. Alleen beheer (service role).
--   Build 197: `free` is nu alleen nog een oud account dat nog gratis toegang heeft (access_until = einde van de gratis toegang,
--   existing_from, als die bekend is); `no_plan` is een account dat een plan nodig heeft (bingr_admin_plan_required) maar geen
--   Lifetime of abonnement heeft (betaalmuur, access "activate").
--   access: free | no_plan | legacy_lifetime (source legacy: cadeau bij de invoering) | lifetime (gekocht, source purchase) |
--           gifted_lifetime (uit het beheer of cadeau: source admin, of Lifetime zonder bron) | monthly | half_year | yearly
--           (lopend Premium-abonnement) | subscription (Premium zonder te vinden abonnement, bijv. vlak voor de spiegel)
--   access_trial: de proefperiode loopt nog; access_provider: stripe | apple | null; access_until: einde van Premium of van
--   een tijdelijke (sandbox-)Lifetime; access_test: het abonnement is een testabonnement; access_extra: een lopend abonnement
--   naast Lifetime (Lifetime wint). Een lopend abonnement = status trialing/active/grace/past_due met access_until in de toekomst.
create or replace function public.bingr_admin_access(p_user uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare p record; s record; has_p boolean; has_s boolean; code text; sub_code text; prov text; trial boolean := false; until_ timestamptz; pr jsonb;
begin
  select * into p from public.account_plans where user_id = p_user;
  has_p := found;
  select * into s from public.premium_subscriptions
   where user_id = p_user and status in ('trialing', 'active', 'grace', 'past_due') and access_until > now()
   order by (mode is distinct from 'test') desc, access_until desc limit 1;
  has_s := found;
  if has_s then
    sub_code := case s.plan when 'month' then 'monthly' when 'half' then 'half_year' when 'year' then 'yearly' end;
  end if;
  if has_p and p.plan = 'lifetime' then
    if p.source = 'subscription' then
      code := coalesce(sub_code, 'subscription');
    elsif p.source = 'legacy' then code := 'legacy_lifetime';
    elsif p.source = 'purchase' then code := 'lifetime';
    else code := 'gifted_lifetime';
    end if;
  elsif has_s then
    code := sub_code;
  else
    pr := public.bingr_admin_plan_required(p_user);
    if (pr ->> 'required')::boolean then code := 'no_plan';
    else code := 'free'; until_ := (pr ->> 'free_until')::timestamptz;
    end if;
  end if;
  if code in ('monthly', 'half_year', 'yearly', 'subscription') then
    if has_s then
      prov := s.provider; until_ := s.access_until; trial := s.status = 'trialing' or coalesce(s.trial_until > now(), false);
    else
      until_ := p.premium_until;
    end if;
  elsif code = 'lifetime' then
    select b.provider into prov from public.billing_purchases b
     where b.user_id = p_user and b.status in ('paid', 'refunded', 'disputed') order by coalesce(b.paid_at, b.created_at) desc limit 1;
    until_ := p.premium_until;
  end if;
  return jsonb_build_object('access', code, 'access_trial', trial, 'access_provider', prov, 'access_until', until_,
    'access_test', coalesce(has_s and s.mode = 'test' and code in ('monthly', 'half_year', 'yearly', 'subscription'), false),
    'access_extra', case when code in ('legacy_lifetime', 'lifetime', 'gifted_lifetime') then sub_code end);
end $$;
revoke all on function public.bingr_admin_access(uuid) from public, anon, authenticated;
grant execute on function public.bingr_admin_access(uuid) to service_role;

-- Build 193: betaaltrechter. Anonieme dagtelling van de betaalstappen die de apps en de website melden (functie billing,
-- actie funnel; _shared/funnel.ts controleert de waarden). Geen account, apparaat of IP-adres; alleen de service role.
-- product en error zijn '' als ze ontbreken (deel van de sleutel). Na 400 dagen weg.
create table if not exists public.billing_funnel_daily (
  day      date not null,
  platform text not null check (platform in ('ios', 'ipados', 'tvos', 'macos', 'android', 'androidtv', 'web', 'windows')),
  step     text not null check (step in ('paywall_shown', 'purchase_started', 'purchase_ok', 'purchase_failed', 'purchase_cancelled',
                                         'restore_started', 'restore_ok', 'restore_failed')),
  product  text not null default '' check (product in ('', 'month', 'half', 'year', 'lifetime')),
  error    text not null default '' check (error ~ '^[a-z0-9_]{0,40}$'),
  n        bigint not null default 0 check (n >= 0),
  primary key (day, platform, step, product, error)
);
alter table public.billing_funnel_daily enable row level security;
revoke all on public.billing_funnel_daily from anon, authenticated;
-- Eén stap tellen (dag in UTC). Hooguit 60 verschillende foutcodes per dag: daarna telt een nieuwe code als 'other', zodat
-- niemand de tabel kan vullen met verzonnen codes. Ongeldige waarden: niets (false).
create or replace function public.bingr_funnel_hit(p_platform text, p_step text, p_product text default '', p_error text default '') returns boolean
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'utc')::date; e text := coalesce(p_error, ''); pr text := coalesce(p_product, '');
begin
  if p_platform is null or p_step is null or e !~ '^[a-z0-9_]{0,40}$' then return false; end if;
  if e <> '' and not exists (select 1 from public.billing_funnel_daily where day = d and error = e)
     and (select count(distinct error) from public.billing_funnel_daily where day = d and error <> '') >= 60 then
    e := 'other';
  end if;
  begin
    insert into public.billing_funnel_daily (day, platform, step, product, error, n) values (d, p_platform, p_step, pr, e, 1)
    on conflict (day, platform, step, product, error) do update set n = public.billing_funnel_daily.n + 1;
  exception when check_violation then return false;
  end;
  if random() < 0.01 then delete from public.billing_funnel_daily where day < d - 400; end if;
  return true;
end $$;
revoke all on function public.bingr_funnel_hit(text, text, text, text) from public, anon, authenticated;
grant execute on function public.bingr_funnel_hit(text, text, text, text) to service_role;

-- Bevestigen van het e-mailadres koppelt ook gast-abonnementen (naast de aankopen van build 167).
create or replace function public.bingr_premium_claim_on_confirm() returns trigger
language plpgsql security definer set search_path = public, auth as $$
begin
  if new.email_confirmed_at is not null and (tg_op = 'INSERT' or old.email_confirmed_at is null or old.email is distinct from new.email) then
    begin perform public.bingr_premium_claim_email(new.id); exception when others then null; end;
  end if;
  return new;
end $$;
revoke all on function public.bingr_premium_claim_on_confirm() from public, anon, authenticated;
drop trigger if exists bingr_premium_claim_on_confirm on auth.users;
create trigger bingr_premium_claim_on_confirm after insert or update of email_confirmed_at, email on auth.users
  for each row execute function public.bingr_premium_claim_on_confirm();
-- <<< unittest premium

-- ============================================================================================================
-- Build 200: accounts zonder plan. Een account dat een plan nodig heeft (bingr_admin_access = 'no_plan': betaalmuur) maar
-- geen Lifetime of abonnement heeft, krijgt twee mails en wordt daarna verwijderd (functie no-plan, pg_cron-taak
-- bingr-no-plan, elk uur; contract in docs/ACCOUNT.md, "Build 200: accounts zonder plan").
--   Klok: since = het moment waarop het account een plan nodig kreeg (nieuw account: aangemaakt; bestaand account: existing_from).
--   24 uur na since mail 1 (mail1); mail 2 (mail2) 40 uur na since en minstens 16 uur na mail 1; verwijderen 48 uur na since en
--   minstens 8 uur na mail 2. Een bestaand account dat al langer geen plan heeft, doorloopt dezelfde stappen vanaf het
--   moment van mail 1 (dag 1 mail 1, mail 2 minstens 16 uur later, verwijderen minstens 8 uur na mail 2).
--   Nooit voor: onbevestigd e-mailadres, testgebruikers (premium.test_users), geblokkeerde accounts, accounts met Lifetime
--   of een lopend abonnement (ook niet als dat tussentijds komt: elke ronde wordt alles opnieuw gecontroleerd, ook vlak
--   voor het verwijderen). Een account met een lopende betaling (incomplete abonnement of pending aankoop, < 48 uur) wordt
--   niet verwijderd. Een mail die blijvend mislukt (adres bestaat niet) stopt het account: zonder mail nooit verwijderen.
--   Instellingen app_settings.no_plan: mail (aan), deletion (AAN: automatisch na 48 uur; uitzetten = alleen tellen), per_run 50, per_day 600, delete_per_run 25.
--   no_plan_notices: één rij per account en stap (uniek: nooit dubbel); alleen de service role; geen adressen of namen.
-- >>> unittest no-plan
insert into public.app_settings (key, value) values
  ('no_plan', '{"mail": true, "deletion": true, "per_run": 50, "per_day": 600, "delete_per_run": 25}'::jsonb)
on conflict (key) do nothing;

create table if not exists public.no_plan_notices (
  user_id    uuid not null references auth.users(id) on delete cascade,
  stage      text not null check (stage in ('mail1', 'mail2')),
  claimed_at timestamptz not null default now(),
  sent_at    timestamptz,
  error      text check (error is null or error ~ '^[a-z0-9_]{1,40}$'),
  primary key (user_id, stage)
);
alter table public.no_plan_notices enable row level security;
revoke all on public.no_plan_notices from anon, authenticated;

-- Eén rij per ronde met activiteit (alleen aantallen; blijft bestaan als het account weg is). dry_run: verwijderen stond uit,
-- would_delete = hoeveel er verwijderd zouden zijn.
create table if not exists public.no_plan_runs (
  id           bigint generated always as identity primary key,
  at           timestamptz not null default now(),
  dry_run      boolean not null,
  mail1        int not null default 0,
  mail2        int not null default 0,
  failed       int not null default 0,
  deleted      int not null default 0,
  would_delete int not null default 0
);
alter table public.no_plan_runs enable row level security;
revoke all on public.no_plan_runs from anon, authenticated;
create index if not exists no_plan_runs_at_idx on public.no_plan_runs (at desc);

create or replace function public.bingr_no_plan_settings() returns jsonb
language sql stable security definer set search_path = public as $$
  select '{"mail": true, "deletion": true, "per_run": 50, "per_day": 600, "delete_per_run": 25}'::jsonb
         || coalesce((select value from public.app_settings where key = 'no_plan'), '{}'::jsonb)
$$;

-- Welke stap een account nu is (puur; dezelfde gevallen als supabase/functions/no-plan/logic.ts, docs/no_plan_cases.json).
--   status per mail: none | busy (geclaimd, loopt) | failed (blijvende fout) | sent. hold = lopende betaling.
--   Terug: new (nog geen 24 uur) | mail1 | wait_mail2 | mail2 | wait_delete | delete | hold | busy | failed
create or replace function public.bingr_no_plan_stage(p_since timestamptz, p_m1_at timestamptz, p_m1 text, p_m2_at timestamptz,
  p_m2 text, p_hold boolean, p_now timestamptz default now()) returns text
language plpgsql immutable as $$
begin
  if p_since > p_now - interval '24 hours' then return 'new'; end if;
  if p_m1 = 'failed' or p_m2 = 'failed' then return 'failed'; end if;
  if p_m1 is distinct from 'sent' then
    return case when p_m1 = 'busy' then 'busy' else 'mail1' end;
  end if;
  if p_m2 is distinct from 'sent' then
    if p_m2 = 'busy' then return 'busy'; end if;
    return case when p_now >= p_m1_at + interval '16 hours' and p_now >= p_since + interval '40 hours' then 'mail2' else 'wait_mail2' end;
  end if;
  if p_hold then return 'hold'; end if;
  return case when p_now >= p_m2_at + interval '8 hours' and p_now >= p_since + interval '48 hours' then 'delete' else 'wait_delete' end;
end $$;

-- Vanaf wanneer dit account een plan nodig heeft (null = nu niet). Zelfde regel als bingr_admin_plan_required, maar met het
-- moment: nieuw account (aangemaakt op of na new_from van zijn platformgroep) = aanmaakmoment; bestaand account = existing_from;
-- build 203: had het account een abonnement of proef, dan het einde daarvan als dat later is.
create or replace function public.bingr_no_plan_since(p_user uuid) returns timestamptz
language plpgsql stable security definer set search_path = public, auth as $$
declare v jsonb; ex timestamptz; created timestamptz; g text; groups text[]; nf timestamptz; mom timestamptz; res timestamptz; pe timestamptz;
begin
  select value into v from public.app_settings where key = 'premium';
  v := coalesce(v, '{}'::jsonb);
  if not coalesce(v -> 'enabled' = 'true'::jsonb, false) then return null; end if;
  ex := case when v ? 'existing_from' then nullif(v ->> 'existing_from', '')::timestamptz else '2026-12-01T00:01:00+01:00'::timestamptz end;
  select u.created_at into created from auth.users u where u.id = p_user;
  if created is null then return null; end if;
  select coalesce(array_agg(distinct case when lower(btrim(coalesce(d.platform, ''))) ~ '^(iphone|ios|ipad|ipados|apple ?tv|tvos|mac|macos|mac catalyst)$'
      then 'apple' else 'other' end), '{}') into groups from public.account_devices d where d.user_id = p_user;
  if cardinality(groups) = 0 then groups := array['other']; end if;
  foreach g in array groups loop
    nf := nullif(v ->> case when g = 'apple' then 'new_from_apple' else 'new_from_web' end, '')::timestamptz;
    if nf is not null and now() >= nf then
      mom := case when created >= nf then created when ex is not null and now() >= ex then ex end;
      if mom is not null then res := least(res, mom); end if;
    end if;
  end loop;
  -- Build 203: had het account een abonnement of proef (ook een opgezegd), dan telt de klok pas vanaf het einde ervan (laatste
  -- einde van de toegang), als dat later is. Een account dat nooit een plan had, telt vanaf het aanmaken (of existing_from).
  if res is not null then
    select max(greatest(x.expires_at, x.access_until, x.trial_until, x.revoked_at)) into pe
      from public.premium_subscriptions x where x.user_id = p_user and x.status <> 'incomplete';
    if pe is not null and pe > res then res := pe; end if;
    -- Build 204: een sandbox-account (TestFlight) krijgt eerst zijn 3 dagen; de 48 uur tellen vanaf het einde daarvan
    select max(p.sandbox_until) into pe from public.account_plans p where p.user_id = p_user and p.sandbox_until is not null;
    if pe is not null and pe > res then res := pe; end if;
  end if;
  return res;
end $$;

-- Build 204: de app meldt bij het inloggen dat dit een sandbox-installatie is (TestFlight, StoreKit: AppTransaction.environment
-- = sandbox). Een nieuw account zonder plan krijgt dan 3 dagen volledige toegang vanaf het aanmaken (tijdelijke sandbox-Lifetime,
-- zoals bij een sandbox-aankoop, build 193), eenmalig. Niet voor testaccounts (die hebben hun eigen regel), niet voor een account
-- dat al een plan of lopend abonnement heeft, niet voor een account ouder dan 3 dagen. Terug: einde van de toegang, of null.
create or replace function public.bingr_sandbox_install(p_user uuid) returns timestamptz
language plpgsql security definer set search_path = public, auth as $$
declare created timestamptz; until_ timestamptz; v jsonb; r record;
begin
  select u.created_at into created from auth.users u where u.id = p_user;
  if created is null then return null; end if;
  select value into v from public.app_settings where key = 'premium';
  if coalesce((v -> 'test_users') ? lower(p_user::text), false) then return null; end if;
  until_ := created + interval '3 days';
  if until_ <= now() then return null; end if;
  if exists (select 1 from public.premium_subscriptions x where x.user_id = p_user and x.access_until > now()) then return null; end if;
  select * into r from public.account_plans where user_id = p_user for update;
  if found and not (r.plan = 'free' and r.sandbox_at is null) then return null; end if;
  insert into public.account_plans (user_id, plan, source, granted_by, premium_until, note, updated_at)
  values (p_user, 'lifetime', 'purchase', 'apple', until_, 'Apple sandbox installatie', now())
  on conflict (user_id) do update set plan = 'lifetime', source = 'purchase', granted_by = 'apple', premium_until = excluded.premium_until,
    note = excluded.note, updated_at = now()
   -- Een gelijktijdige aankoop of toekenning (de rij bestond bij het lezen nog niet) mag nooit worden teruggezet naar 3 dagen
   where public.account_plans.plan = 'free' and public.account_plans.sandbox_at is null;
  if not found then return null; end if;
  return until_;
end $$;
revoke all on function public.bingr_sandbox_install(uuid) from public, anon, authenticated;
grant execute on function public.bingr_sandbox_install(uuid) to service_role;

-- Alle accounts die nu in aanmerking komen, met hun stap. p_user = alleen dat account.
create or replace function public.bingr_no_plan_state(p_user uuid default null)
returns table (user_id uuid, created_at timestamptz, since timestamptz, m1_at timestamptz, m1 text, m2_at timestamptz, m2 text,
               hold boolean, stage text)
language sql stable security definer set search_path = public, auth as $$
  with tests as (select coalesce(value -> 'test_users', '[]'::jsonb) t from public.app_settings where key = 'premium'
                 union all select '[]'::jsonb where not exists (select 1 from public.app_settings where key = 'premium') limit 1),
  c as (
    select u.id, u.created_at, public.bingr_no_plan_since(u.id) as since
      from auth.users u
     where (p_user is null or u.id = p_user)
       and u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null
       and (u.banned_until is null or u.banned_until <= now())
       and not exists (select 1 from public.account_blocks k where k.user_id = u.id and k.lifted_at is null and (k.until is null or k.until > now()))
       and not exists (select 1 from public.account_plans p where p.user_id = u.id and p.plan = 'lifetime')
       and not exists (select 1 from public.premium_subscriptions s where s.user_id = u.id
                        and s.status in ('trialing', 'active', 'grace', 'past_due') and s.access_until > now())
       and not exists (select 1 from tests where tests.t ? lower(u.id::text))
  ), e as (
    select c.* from c where c.since is not null and (public.bingr_admin_access(c.id) ->> 'access') = 'no_plan'
  ), f as (
    select e.id, e.created_at, e.since,
      n1.sent_at as m1_at,
      case when n1.user_id is null then 'none' when n1.sent_at is not null then 'sent' when n1.error is not null then 'failed'
           when n1.claimed_at > now() - interval '30 minutes' then 'busy' else 'none' end as m1,
      n2.sent_at as m2_at,
      case when n2.user_id is null then 'none' when n2.sent_at is not null then 'sent' when n2.error is not null then 'failed'
           when n2.claimed_at > now() - interval '30 minutes' then 'busy' else 'none' end as m2,
      (exists (select 1 from public.premium_subscriptions s where s.user_id = e.id and s.status = 'incomplete' and s.updated_at > now() - interval '48 hours')
       or exists (select 1 from public.billing_purchases b where b.user_id = e.id and b.status = 'pending' and b.created_at > now() - interval '48 hours')) as hold
    from e
    left join public.no_plan_notices n1 on n1.user_id = e.id and n1.stage = 'mail1'
    left join public.no_plan_notices n2 on n2.user_id = e.id and n2.stage = 'mail2'
  )
  select f.id, f.created_at, f.since, f.m1_at, f.m1, f.m2_at, f.m2, f.hold,
         public.bingr_no_plan_stage(f.since, f.m1_at, f.m1, f.m2_at, f.m2, f.hold, now())
    from f
$$;

-- Volgende ontvangers van een mail claimen (oudste eerst). De rij in no_plan_notices is de claim: een tweede ronde of
-- tabblad krijgt hetzelfde account nooit; een claim die na 30 minuten nog niet is afgerond wordt opnieuw gegeven.
-- Begrensd door per_run/p_batch en per_day (mails van de laatste 24 uur). Terug: [{id, email, lang, country, first_name, created_at}].
create or replace function public.bingr_no_plan_claim(p_stage text, p_batch int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare s jsonb := public.bingr_no_plan_settings(); cap int; n int; ids uuid[]; got uuid[]; rows jsonb;
begin
  if p_stage not in ('mail1', 'mail2') or (s ->> 'mail')::boolean is not true then return '[]'::jsonb; end if;
  cap := coalesce((s ->> 'per_day')::int, 600) - coalesce((select sum(r.mail1 + r.mail2) from public.no_plan_runs r where r.at > now() - interval '24 hours'), 0);
  n := least(greatest(coalesce(p_batch, 50), 0), cap, 200);
  if n <= 0 then return '[]'::jsonb; end if;
  select array_agg(x.user_id) into ids from (
    select st.user_id from public.bingr_no_plan_state() st where st.stage = p_stage order by st.since, st.user_id limit n) x;
  if ids is null then return '[]'::jsonb; end if;
  with ins as (
    insert into public.no_plan_notices as nn (user_id, stage, claimed_at)
    select i, p_stage, now() from unnest(ids) i
    on conflict (user_id, stage) do update set claimed_at = now()
      where nn.sent_at is null and nn.error is null and nn.claimed_at < now() - interval '30 minutes'
    returning nn.user_id)
  select array_agg(ins.user_id) into got from ins;
  select jsonb_agg(jsonb_build_object('id', u.id, 'email', u.email, 'lang', u.raw_user_meta_data ->> 'lang',
           'country', (select ac.country from public.account_country ac where ac.user_id = u.id),
           'first_name', nullif(btrim(u.raw_user_meta_data ->> 'first_name'), ''), 'created_at', u.created_at) order by u.created_at)
    into rows from auth.users u where u.id = any(coalesce(got, '{}'));
  return coalesce(rows, '[]'::jsonb);
end $$;

-- Resultaat: sent -> sent_at; failed -> blijvende fout (code, nooit opnieuw); retry -> claim weg (volgende ronde opnieuw).
create or replace function public.bingr_no_plan_mark(p_stage text, p_sent uuid[], p_failed uuid[], p_codes text[], p_retry uuid[])
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ns int; nf int; nr int;
begin
  if p_stage not in ('mail1', 'mail2') then return null; end if;
  update public.no_plan_notices set sent_at = now(), error = null where stage = p_stage and sent_at is null and user_id = any(coalesce(p_sent, '{}'));
  get diagnostics ns = row_count;
  update public.no_plan_notices n set error = case when f.code ~ '^[a-z0-9_]{1,40}$' then f.code else 'error' end
    from unnest(coalesce(p_failed, '{}'), coalesce(p_codes, '{}')) as f(id, code) where n.user_id = f.id and n.stage = p_stage and n.sent_at is null;
  get diagnostics nf = row_count;
  delete from public.no_plan_notices where stage = p_stage and sent_at is null and error is null and user_id = any(coalesce(p_retry, '{}'));
  get diagnostics nr = row_count;
  return jsonb_build_object('sent', ns, 'failed', nf, 'retry', nr);
end $$;

-- Accounts die nu verwijderd mogen worden (alleen als deletion aan staat; anders leeg). Controleer elk account vlak voor het
-- verwijderen nog eens met bingr_no_plan_delete_check.
create or replace function public.bingr_no_plan_delete_due(p_batch int) returns uuid[]
language plpgsql security definer set search_path = public, auth as $$
declare s jsonb := public.bingr_no_plan_settings(); ids uuid[];
begin
  if (s ->> 'deletion')::boolean is not true then return '{}'; end if;
  select array_agg(x.user_id) into ids from (
    select st.user_id from public.bingr_no_plan_state() st where st.stage = 'delete' order by st.since, st.user_id
     limit least(greatest(coalesce(p_batch, 25), 0), 200)) x;
  return coalesce(ids, '{}');
end $$;
create or replace function public.bingr_no_plan_delete_check(p_user uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select coalesce((public.bingr_no_plan_settings() ->> 'deletion')::boolean, false)
     and exists (select 1 from public.bingr_no_plan_state(p_user) st where st.stage = 'delete')
$$;

-- Eén rij per ronde met activiteit; dry_run = deletion stond uit (dan telt would_delete: hoeveel er nu verwijderd zouden worden).
create or replace function public.bingr_no_plan_run_log(p_mail1 int, p_mail2 int, p_failed int, p_deleted int) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare dry boolean := not coalesce((public.bingr_no_plan_settings() ->> 'deletion')::boolean, false); w int := 0;
begin
  if dry then select count(*) into w from public.bingr_no_plan_state() st where st.stage = 'delete'; end if;
  if coalesce(p_mail1, 0) + coalesce(p_mail2, 0) + coalesce(p_failed, 0) + coalesce(p_deleted, 0) + w > 0 then
    insert into public.no_plan_runs (dry_run, mail1, mail2, failed, deleted, would_delete)
    values (dry, greatest(coalesce(p_mail1, 0), 0), greatest(coalesce(p_mail2, 0), 0), greatest(coalesce(p_failed, 0), 0), greatest(coalesce(p_deleted, 0), 0), w);
  end if;
  delete from public.no_plan_runs where at < now() - interval '400 days';
  return jsonb_build_object('dry_run', dry, 'would_delete', w);
end $$;

-- Beheer (functie admin in bingr-beheer, bingr-beheer PR #6): overzicht zonder e-mailadressen of id's.
--   {deletion_enabled, counts: {waiting_mail1, mail1_sent, mail2_sent, deletable, deleted}, hours: {mail1, mail2, delete},
--    recent: [{stage: mail1|mail2|deleted, at}], stages: {new, mail1, wait_mail2, mail2, wait_delete, delete, hold, busy, failed},
--    settings, totals_24h, totals_7d}
--   waiting_mail1 = nog geen mail 1 (stap new of mail1); mail1_sent / mail2_sent = accounts in het traject met die mail verstuurd;
--   deletable = stap delete (ook als verwijderen uit staat); deleted = totaal verwijderd (no_plan_runs); recent: laatste p_recent
--   (1-100, standaard 20) verzonden mails en verwijderingen, nieuwste eerst. Alleen de service role.
create or replace function public.bingr_admin_no_plan_overview(p_recent int default 20) returns jsonb
language sql stable security definer set search_path = public, auth as $$
  with s as materialized (select * from public.bingr_no_plan_state())
  select jsonb_build_object(
    'deletion_enabled', coalesce((public.bingr_no_plan_settings() ->> 'deletion')::boolean, false),
    'counts', jsonb_build_object(
      'waiting_mail1', (select count(*) from s where stage in ('new', 'mail1')),
      'mail1_sent', (select count(*) from s where m1 = 'sent'),
      'mail2_sent', (select count(*) from s where m2 = 'sent'),
      'deletable', (select count(*) from s where stage = 'delete'),
      'deleted', (select coalesce(sum(deleted), 0) from public.no_plan_runs)),
    'hours', jsonb_build_object('mail1', 24, 'mail2', 40, 'delete', 48),
    'recent', coalesce((select jsonb_agg(jsonb_build_object('stage', e.stage, 'at', e.at) order by e.at desc)
        from (select x.stage, x.at from (
                select n.stage, n.sent_at as at from public.no_plan_notices n where n.sent_at is not null
                union all
                select 'deleted', r.at from public.no_plan_runs r, generate_series(1, least(r.deleted, 100)) g where r.deleted > 0) x
              order by x.at desc limit least(greatest(coalesce(p_recent, 20), 1), 100)) e), '[]'::jsonb),
    'stages', jsonb_build_object('new', 0, 'mail1', 0, 'wait_mail2', 0, 'mail2', 0, 'wait_delete', 0, 'delete', 0, 'hold', 0, 'busy', 0, 'failed', 0)
              || coalesce((select jsonb_object_agg(x.stage, x.n) from (select stage, count(*) as n from s group by stage) x), '{}'::jsonb),
    'settings', public.bingr_no_plan_settings(),
    'totals_24h', (select jsonb_build_object('mail1', coalesce(sum(mail1), 0), 'mail2', coalesce(sum(mail2), 0), 'failed', coalesce(sum(failed), 0), 'deleted', coalesce(sum(deleted), 0))
                     from public.no_plan_runs where at > now() - interval '24 hours'),
    'totals_7d', (select jsonb_build_object('mail1', coalesce(sum(mail1), 0), 'mail2', coalesce(sum(mail2), 0), 'failed', coalesce(sum(failed), 0), 'deleted', coalesce(sum(deleted), 0))
                    from public.no_plan_runs where at > now() - interval '7 days'))
$$;

-- Lijst accounts per stap (extra, niet in het overzicht): {total, users: [{id, email, created_at, since, stage, mail1_at, mail2_at, hold}]},
-- p_limit 1-200. Heeft e-mailadressen: alleen binnen de beveiligde adminfunctie, nooit loggen of in de repo.
create or replace function public.bingr_admin_no_plan_list(p_stage text default null, p_limit int default 50, p_offset int default 0) returns jsonb
language sql stable security definer set search_path = public, auth as $$
  with s as materialized (select * from public.bingr_no_plan_state() where p_stage is null or stage = p_stage)
  select jsonb_build_object('total', (select count(*) from s), 'users', coalesce((select jsonb_agg(jsonb_build_object('id', y.user_id, 'email', y.email,
      'created_at', y.created_at, 'since', y.since, 'stage', y.stage, 'mail1_at', y.m1_at, 'mail2_at', y.m2_at, 'hold', y.hold) order by y.since, y.user_id)
    from (select s.*, u.email from s join auth.users u on u.id = s.user_id order by s.since, s.user_id
          offset greatest(coalesce(p_offset, 0), 0) limit least(greatest(coalesce(p_limit, 50), 1), 200)) y), '[]'::jsonb))
$$;

-- Verwijderen aan of uit zetten (standaard UIT: dan telt de functie alleen wat er verwijderd zou worden). Terug: de instellingen.
create or replace function public.bingr_admin_no_plan_set_deletion(p_enabled boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_enabled is null then raise exception 'bad_no_plan_settings' using errcode = '22023'; end if;
  insert into public.app_settings (key, value, updated_at) values ('no_plan', jsonb_build_object('deletion', p_enabled), now())
    on conflict (key) do update set value = public.app_settings.value || jsonb_build_object('deletion', p_enabled), updated_at = now();
  return public.bingr_no_plan_settings();
end $$;
-- Mails aan of uit (noodrem; verwijderen volgt daarna vanzelf niet meer, want zonder mails komt niemand bij het verwijderen).
create or replace function public.bingr_admin_no_plan_set_mail(p_enabled boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_enabled is null then raise exception 'bad_no_plan_settings' using errcode = '22023'; end if;
  insert into public.app_settings (key, value, updated_at) values ('no_plan', jsonb_build_object('mail', p_enabled), now())
    on conflict (key) do update set value = public.app_settings.value || jsonb_build_object('mail', p_enabled), updated_at = now();
  return public.bingr_no_plan_settings();
end $$;

revoke all on function public.bingr_no_plan_settings() from public, anon, authenticated;
revoke all on function public.bingr_no_plan_stage(timestamptz, timestamptz, text, timestamptz, text, boolean, timestamptz) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_since(uuid) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_state(uuid) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_claim(text, int) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_mark(text, uuid[], uuid[], text[], uuid[]) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_delete_due(int) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_delete_check(uuid) from public, anon, authenticated;
revoke all on function public.bingr_no_plan_run_log(int, int, int, int) from public, anon, authenticated;
revoke all on function public.bingr_admin_no_plan_overview(int) from public, anon, authenticated;
revoke all on function public.bingr_admin_no_plan_list(text, int, int) from public, anon, authenticated;
revoke all on function public.bingr_admin_no_plan_set_deletion(boolean) from public, anon, authenticated;
revoke all on function public.bingr_admin_no_plan_set_mail(boolean) from public, anon, authenticated;
grant execute on function public.bingr_no_plan_settings() to service_role;
grant execute on function public.bingr_no_plan_stage(timestamptz, timestamptz, text, timestamptz, text, boolean, timestamptz) to service_role;
grant execute on function public.bingr_no_plan_since(uuid) to service_role;
grant execute on function public.bingr_no_plan_state(uuid) to service_role;
grant execute on function public.bingr_no_plan_claim(text, int) to service_role;
grant execute on function public.bingr_no_plan_mark(text, uuid[], uuid[], text[], uuid[]) to service_role;
grant execute on function public.bingr_no_plan_delete_due(int) to service_role;
grant execute on function public.bingr_no_plan_delete_check(uuid) to service_role;
grant execute on function public.bingr_no_plan_run_log(int, int, int, int) to service_role;
grant execute on function public.bingr_admin_no_plan_overview(int) to service_role;
grant execute on function public.bingr_admin_no_plan_list(text, int, int) to service_role;
grant execute on function public.bingr_admin_no_plan_set_deletion(boolean) to service_role;
grant execute on function public.bingr_admin_no_plan_set_mail(boolean) to service_role;
-- <<< unittest no-plan


-- ============================================================================================================
-- Omzet: Apple-aankopen uit App Store Connect (Sales and Trends; functie apple-sales, docs/ACCOUNT.md "Omzet: Apple (App
-- Store Connect)"). Eigen blok: alleen de tabel apple_sales_daily, de instellingen fx_rates / apple_commission en de
-- functies hieronder. Bron van de waarheid voor het geld van Apple (billing_purchases blijft voor de koppeling aan accounts).
-- Per dag (rapportdag van Apple), soort (sale / refund = negatieve units), land, valuta's, product en klantprijs: units
-- (positief), customer_price (per stuk, wat de klant betaalt, incl. btw) en developer_proceeds (opbrengst per stuk, in
-- proceeds_currency). Geen persoonsgegevens: het rapport heeft die ook niet. Alleen de service role.
-- >>> unittest apple-sales
create table if not exists public.apple_sales_daily (
  id                 bigint generated always as identity primary key,
  date               date not null,
  kind               text not null default 'sale' check (kind in ('sale', 'refund')),
  product_id         text not null check (product_id ~ '^[A-Za-z0-9._-]{1,100}$'),
  country            text not null check (country ~ '^[A-Z]{2}$'),
  customer_currency  text not null check (customer_currency ~ '^[A-Z]{3}$'),
  proceeds_currency  text not null check (proceeds_currency ~ '^[A-Z]{3}$'),
  units              int not null check (units > 0),
  customer_price     numeric(14, 4) not null check (customer_price >= 0),
  developer_proceeds numeric(14, 4) not null check (developer_proceeds >= 0),
  fetched_at         timestamptz not null default now()
);
create unique index if not exists apple_sales_daily_key
  on public.apple_sales_daily (date, kind, country, customer_currency, proceeds_currency, product_id, customer_price);
create index if not exists apple_sales_daily_date_idx on public.apple_sales_daily (date);
alter table public.apple_sales_daily enable row level security;
revoke all on public.apple_sales_daily from anon, authenticated;
-- Instellingen (in te stellen in het beheer, actie revenue_apple_set): fx_rates = handmatige koersen die voorgaan, EUR per 1 eenheid
-- ({"USD": 0.92, …}; zonder die koers geldt de dagkoers uit apple_fx_daily, zie hieronder), apple_commission = commissie van Apple in % van de prijs zonder btw (15 =
-- Small Business Program, anders 30). Een bestaande waarde blijft staan.
insert into public.app_settings (key, value) values ('fx_rates', '{}'::jsonb), ('apple_commission', '{"rate": 15}'::jsonb)
on conflict (key) do nothing;

-- Eén dag overschrijven (idempotent): alles van die dag weg, dan de nieuwe rijen (samengevoegd op de unieke sleutel).
-- Alles of niets: een ongeldige rij laat de oude rijen staan. Terug: aantal rijen.
create or replace function public.bingr_apple_sales_put(p_date date, p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if p_date is null or p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 5000 then
    raise exception 'bad_apple_sales' using errcode = '22023';
  end if;
  delete from public.apple_sales_daily where date = p_date;
  insert into public.apple_sales_daily (date, kind, product_id, country, customer_currency, proceeds_currency, units, customer_price, developer_proceeds)
  select p_date, k, pid, c, cc, pc, sum(u)::int, price, round(sum(u * dev) / nullif(sum(u), 0), 4)
    from (select coalesce(r->>'kind', 'sale') k, r->>'product_id' pid, upper(r->>'country') c, upper(r->>'customer_currency') cc,
                 upper(r->>'proceeds_currency') pc, (r->>'units')::int u, round((r->>'customer_price')::numeric, 4) price,
                 (r->>'developer_proceeds')::numeric dev
            from jsonb_array_elements(p_rows) r) x
   group by k, pid, c, cc, pc, price;
  get diagnostics n = row_count;
  return n;
end $$;
-- Stand voor "Apple bijgewerkt t/m": through gaat nooit terug; last_run = de laatste ronde (alleen aantallen).
create or replace function public.bingr_apple_sales_status_set(p_through date, p_run jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare old date; v jsonb;
begin
  select case when (value->>'through') ~ '^\d{4}-\d{2}-\d{2}$' then (value->>'through')::date end into old
    from public.app_settings where key = 'apple_sales_status';
  v := jsonb_build_object('through', greatest(old, p_through)::text,
         'last_run', case when p_run is not null and jsonb_typeof(p_run) = 'object' and length(p_run::text) <= 1000 then p_run end);
  insert into public.app_settings (key, value, updated_at) values ('apple_sales_status', v, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  return v;
end $$;

-- Omrekenen naar EUR: EUR blijft gelijk, anders met de vaste koers uit fx_rates; zonder koers null (apart tonen).
create or replace function public.bingr_apple_eur(p_amount numeric, p_currency text, p_rates jsonb) returns numeric
language sql immutable set search_path = '' as $$
  select case when upper(p_currency) = 'EUR' then p_amount
              when jsonb_typeof(p_rates -> upper(p_currency)) = 'number' and (p_rates ->> upper(p_currency))::numeric > 0
                then p_amount * (p_rates ->> upper(p_currency))::numeric
              end
$$;
create or replace function public.bingr_apple_fx() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select value from public.app_settings where key = 'fx_rates' and jsonb_typeof(value) = 'object'), '{}'::jsonb)
$$;
-- Dagkoersen (ECB via frankfurter.app, door apple-sales opgehaald): EUR per 1 eenheid, per rapportdag. Zo telt elke
-- verkoop mee tegen de koers van zijn eigen dag en veranderen oude euro-bedragen niet meer. Alleen de service role.
create table if not exists public.apple_fx_daily (
  date         date not null,
  currency     text not null check (currency ~ '^[A-Z]{3}$' and currency <> 'EUR'),
  eur_per_unit numeric(18, 8) not null check (eur_per_unit > 0 and eur_per_unit < 100000),
  fetched_at   timestamptz not null default now(),
  primary key (date, currency)
);
alter table public.apple_fx_daily enable row level security;
revoke all on public.apple_fx_daily from anon, authenticated;
-- Koers voor een valuta op een dag: EUR = 1; een handmatige koers uit fx_rates gaat voor; anders de laatste dagkoers op of
-- vóór die dag (hoogstens 10 dagen terug, voor weekenden en feestdagen); zonder koers null (apart tonen).
create or replace function public.bingr_apple_rate(p_currency text, p_day date, p_rates jsonb) returns numeric
language sql stable set search_path = '' as $$
  select case when upper(p_currency) = 'EUR' then 1::numeric
              when jsonb_typeof(p_rates -> upper(p_currency)) = 'number' and (p_rates ->> upper(p_currency))::numeric > 0
                then (p_rates ->> upper(p_currency))::numeric
              else (select d.eur_per_unit from public.apple_fx_daily d
                     where d.currency = upper(p_currency) and d.date <= p_day and d.date > p_day - 10 order by d.date desc limit 1)
         end
$$;
-- Dagkoersen opslaan: [{date, currency, eur_per_unit}], alles of niets (een ongeldige rij = fout), max. 2000, idempotent.
create or replace function public.bingr_apple_fx_put(p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 2000 then
    raise exception 'bad_apple_fx' using errcode = '22023';
  end if;
  insert into public.apple_fx_daily (date, currency, eur_per_unit)
  select (r->>'date')::date, upper(r->>'currency'), round((r->>'eur_per_unit')::numeric, 8)
    from jsonb_array_elements(p_rows) r
  on conflict (date, currency) do update set eur_per_unit = excluded.eur_per_unit, fetched_at = now();
  get diagnostics n = row_count;
  return n;
end $$;
-- Welke dagkoersen ontbreken nog: per rapportdag (gisteren of eerder) de valuta's (klantprijs of opbrengst, niet EUR) van
-- de verkooprijen zonder koers voor precies die dag. Nieuwste dagen eerst, max. p_limit dagen.
create or replace function public.bingr_apple_fx_missing(p_limit int default 60) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('date', d, 'currencies', c) order by d desc), '[]'::jsonb)
    from (select x.date d, jsonb_agg(distinct x.cur order by x.cur) c
            from (select s.date, v.cur from public.apple_sales_daily s
                    cross join lateral (values (s.customer_currency), (s.proceeds_currency)) v(cur)
                   where v.cur <> 'EUR' and s.date < current_date) x
           where not exists (select 1 from public.apple_fx_daily f where f.date = x.date and f.currency = x.cur)
           group by x.date order by x.date desc limit greatest(1, least(coalesce(p_limit, 60), 400))) y
$$;
create or replace function public.bingr_apple_commission() returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select case when (value->>'rate') ~ '^\d{1,2}(\.\d{1,2})?$' and (value->>'rate')::numeric <= 50
                               then (value->>'rate')::numeric end from public.app_settings where key = 'apple_commission'), 15)
$$;
-- Alle rijen met hun moment (12:00 Nederlandse tijd van de rapportdag) en bedragen in eurocent (units × prijs per stuk);
-- ok = beide valuta om te rekenen. Het salesrapport heeft alleen echte (Production) aankopen: in de modus test niets.
create or replace function public.bingr_apple_sales_rows(p_mode text)
returns table (at timestamptz, day date, kind text, country text, units int, gross bigint, proceeds bigint, ok boolean,
               customer_currency text, proceeds_currency text, customer_price numeric, developer_proceeds numeric)
language sql stable security definer set search_path = public as $$
  with fx as (select public.bingr_apple_fx() r)
  select (s.date + time '12:00') at time zone 'Europe/Amsterdam', s.date, s.kind, s.country, s.units,
         round(s.units * s.customer_price * c.cr * 100)::bigint,
         round(s.units * s.developer_proceeds * c.pr * 100)::bigint,
         c.cr is not null and c.pr is not null,
         s.customer_currency, s.proceeds_currency, s.customer_price, s.developer_proceeds
    from public.apple_sales_daily s cross join fx
    cross join lateral (select public.bingr_apple_rate(s.customer_currency, s.date, fx.r) cr,
                               public.bingr_apple_rate(s.proceeds_currency, s.date, fx.r) pr) c
   where coalesce(p_mode, 'all') not in ('test', 'web_test')
$$;
-- Totalen van één tijdvak (eurocent): verkopen en terugbetalingen apart, wat niet om te rekenen is per valuta, per land, en
-- hoeveel Apple-aankopen in die tijd via apple_verify aan een account gekoppeld zijn (billing_purchases, op paid_at).
create or replace function public.bingr_apple_sales_sum(p_from timestamptz, p_to timestamptz, p_mode text) returns jsonb
language sql stable security definer set search_path = public as $$
  with s as (select * from public.bingr_apple_sales_rows(p_mode) r where r.at >= p_from and r.at < p_to), fx as (select public.bingr_apple_fx() r)
  select jsonb_build_object(
    'units', coalesce((select sum(units) from s where ok and kind = 'sale'), 0),
    'gross', coalesce((select sum(gross) from s where ok and kind = 'sale'), 0),
    'proceeds', coalesce((select sum(proceeds) from s where ok and kind = 'sale'), 0),
    'refund_units', coalesce((select sum(units) from s where ok and kind = 'refund'), 0),
    'refunds', coalesce((select sum(gross) from s where ok and kind = 'refund'), 0),
    'refund_proceeds', coalesce((select sum(proceeds) from s where ok and kind = 'refund'), 0),
    'unconverted', (select coalesce(jsonb_agg(jsonb_build_object('currency', c, 'units', u, 'refund_units', ru) order by c), '[]'::jsonb)
                      from (select case when public.bingr_apple_rate(s.customer_currency, s.day, fx.r) is null then s.customer_currency else s.proceeds_currency end c,
                                   coalesce(sum(s.units) filter (where s.kind = 'sale'), 0) u, coalesce(sum(s.units) filter (where s.kind = 'refund'), 0) ru
                              from s cross join fx where not s.ok group by 1) x),
    'by_country', (select coalesce(jsonb_agg(jsonb_build_object('key', k, 'count', c, 'gross', g) order by g desc, k), '[]'::jsonb)
                     from (select country k, sum(units) c, sum(gross) g from s where ok and kind = 'sale' group by 1) x),
    'linked', (select count(*) from public.billing_purchases b where b.provider = 'apple' and b.status in ('paid', 'refunded', 'disputed')
                 and b.paid_at >= p_from and b.paid_at < p_to and (coalesce(p_mode, 'all') not in ('live', 'test') or b.environment = p_mode)))
$$;
-- Beheer, tab Omzet (functie admin, actie revenue): de Apple-kant naast bingr_admin_revenue (website, modus web_*). Zelfde
-- p_edges en p_ranges. Antwoord {commission, fx_rates, status: {through, last_run}, rows, first_date, last_date,
-- series: {units, gross, proceeds, refund_units, refunds, refund_proceeds: [per tijdvak]}, ranges: {key: bingr_apple_sales_sum}}.
create or replace function public.bingr_admin_revenue_apple(p_edges timestamptz[], p_mode text default 'all', p_ranges jsonb default '[]'::jsonb)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare n int := coalesce(array_length(p_edges, 1), 0) - 1; base text; rg jsonb; ranges jsonb := '{}'::jsonb;
begin
  if n < 1 or n > 1000 or array_position(p_edges, null) is not null then return null; end if;
  if exists (select 1 from generate_series(1, n) i where p_edges[i] >= p_edges[i + 1]) then return null; end if;
  if p_mode is null or p_mode not in ('live', 'test', 'all') then return null; end if;
  if jsonb_typeof(p_ranges) <> 'array' or jsonb_array_length(p_ranges) > 8 then return null; end if;
  for rg in select * from jsonb_array_elements(p_ranges) loop
    if coalesce(rg->>'key', '') !~ '^[a-z_]{1,20}$' or (rg->>'from') is null or (rg->>'to') is null then return null; end if;
    ranges := ranges || jsonb_build_object(rg->>'key', public.bingr_apple_sales_sum((rg->>'from')::timestamptz, (rg->>'to')::timestamptz, p_mode));
  end loop;
  base := format(' from public.bingr_apple_sales_rows(%L) s where s.ok and s.at >= $2 and s.at < $3', p_mode);
  return jsonb_build_object(
    'commission', public.bingr_apple_commission(), 'fx_rates', public.bingr_apple_fx(),
    'fx_daily', (select coalesce(jsonb_object_agg(l.currency, jsonb_build_object('date', l.date, 'eur_per_unit', l.eur_per_unit)), '{}'::jsonb)
                   from (select distinct on (currency) currency, date, eur_per_unit from public.apple_fx_daily order by currency, date desc) l),
    'fx_days', (select count(distinct date) from public.apple_fx_daily),
    'status', (select value from public.app_settings where key = 'apple_sales_status'),
    'rows', (select count(*) from public.apple_sales_daily),
    'first_date', (select min(date) from public.apple_sales_daily), 'last_date', (select max(date) from public.apple_sales_daily),
    'series', jsonb_build_object(
      'units', public.bingr_insights_bin(p_edges, 'select s.at, s.units' || base || ' and s.kind = ''sale'''),
      'gross', public.bingr_insights_bin(p_edges, 'select s.at, s.gross' || base || ' and s.kind = ''sale'''),
      'proceeds', public.bingr_insights_bin(p_edges, 'select s.at, s.proceeds' || base || ' and s.kind = ''sale'''),
      'refund_units', public.bingr_insights_bin(p_edges, 'select s.at, s.units' || base || ' and s.kind = ''refund'''),
      'refunds', public.bingr_insights_bin(p_edges, 'select s.at, s.gross' || base || ' and s.kind = ''refund'''),
      'refund_proceeds', public.bingr_insights_bin(p_edges, 'select s.at, s.proceeds' || base || ' and s.kind = ''refund''')),
    'ranges', ranges);
end $$;
-- CSV van de tab Omzet: de Apple-regels per dag (rapportdag, soort, land, aantal, valuta's, prijs, opbrengst en in euro).
create or replace function public.bingr_admin_apple_sales_rows(p_from timestamptz, p_to timestamptz, p_mode text default 'all') returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('day', x.day, 'kind', x.kind, 'country', x.country, 'units', x.units,
           'customer_currency', x.customer_currency, 'proceeds_currency', x.proceeds_currency, 'customer_price', x.customer_price,
           'developer_proceeds', x.developer_proceeds, 'rate', public.bingr_apple_rate(x.customer_currency, x.day, public.bingr_apple_fx()), 'gross', case when x.ok then x.gross end, 'proceeds', case when x.ok then x.proceeds end)
           order by x.day, x.kind, x.country), '[]'::jsonb)
    from (select * from public.bingr_apple_sales_rows(p_mode) r
           where p_from is not null and p_to is not null and r.at >= p_from and r.at < p_to order by r.day limit 5000) x
$$;
-- Overzicht (bingr_admin_stats): Apple-omzet in eurocent over alles (verkopen − terugbetalingen) en het aantal stuks.
create or replace function public.bingr_apple_sales_total() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('count', (s->>'units')::bigint - (s->>'refund_units')::bigint, 'cents', (s->>'gross')::bigint - (s->>'refunds')::bigint)
    from (select public.bingr_apple_sales_sum('-infinity'::timestamptz, 'infinity'::timestamptz, 'all') s) x
$$;
revoke all on function public.bingr_apple_sales_put(date, jsonb) from public, anon, authenticated;
revoke all on function public.bingr_apple_sales_status_set(date, jsonb) from public, anon, authenticated;
revoke all on function public.bingr_apple_eur(numeric, text, jsonb) from public, anon, authenticated;
revoke all on function public.bingr_apple_rate(text, date, jsonb) from public, anon, authenticated, service_role;
revoke all on function public.bingr_apple_fx_put(jsonb) from public, anon, authenticated;
revoke all on function public.bingr_apple_fx_missing(int) from public, anon, authenticated;
revoke all on function public.bingr_apple_fx() from public, anon, authenticated, service_role;
revoke all on function public.bingr_apple_commission() from public, anon, authenticated, service_role;
revoke all on function public.bingr_apple_sales_rows(text) from public, anon, authenticated, service_role;
revoke all on function public.bingr_apple_sales_sum(timestamptz, timestamptz, text) from public, anon, authenticated, service_role;
revoke all on function public.bingr_apple_sales_total() from public, anon, authenticated, service_role;
revoke all on function public.bingr_admin_revenue_apple(timestamptz[], text, jsonb) from public, anon, authenticated;
revoke all on function public.bingr_admin_apple_sales_rows(timestamptz, timestamptz, text) from public, anon, authenticated;
grant execute on function public.bingr_apple_sales_put(date, jsonb) to service_role;
grant execute on function public.bingr_apple_fx_put(jsonb) to service_role;
grant execute on function public.bingr_apple_fx_missing(int) to service_role;
grant execute on function public.bingr_apple_sales_status_set(date, jsonb) to service_role;
grant execute on function public.bingr_admin_revenue_apple(timestamptz[], text, jsonb) to service_role;
grant execute on function public.bingr_admin_apple_sales_rows(timestamptz, timestamptz, text) to service_role;
-- <<< unittest apple-sales

-- ============================================================================================================
-- Build 171 (docs/ACCOUNT.md, "Build 171"): crashrapporten (eigen, zonder derde partij) en "Stoppen op dat apparaat".
-- Crashrapporten: device-auth actie crash_report schrijft via bingr_crash_report (alleen de service role). Geen e-mail, geen
-- account-id: account_hash en device_hash zijn HMAC's (device-auth, _shared/sealed.ts keyedHash). message (max. 500 tekens)
-- en stack (max. 16 KB) zijn door de app en de server opgeschoond (geen URL's, IP's, e-mailadressen of tokens). Groepen per
-- signature met de status uit het beheer (opgelost in build N; daarna een rapport van build >= N = teruggekomen).
-- Opschonen: na 90 dagen weg (pg_cron bingr-crash-cleanup, dagelijks).
-- >>> unittest crash
create table if not exists public.crash_groups (
  signature      text primary key check (length(signature) between 1 and 200),
  kind           text not null check (kind in ('crash', 'anr', 'error')),
  first_seen     timestamptz not null default now(),
  last_seen      timestamptz not null default now(),
  resolved_build int check (resolved_build is null or resolved_build > 0),
  resolved_at    timestamptz,
  regressed_at   timestamptz,
  -- voor de pushmelding van het beheer (functie push): 'new' = nieuwe groep, 'regressed' = teruggekomen; push zet hem op null
  pending_notice text check (pending_notice is null or pending_notice in ('new', 'regressed')),
  updated_at     timestamptz not null default now()
);
alter table public.crash_groups enable row level security;
revoke all on public.crash_groups from anon, authenticated;

create table if not exists public.crash_reports (
  id           bigint generated always as identity primary key,
  created_at   timestamptz not null default now(),
  signature    text not null check (length(signature) between 1 and 200),
  platform     text not null check (platform in ('ios', 'ipados', 'tvos', 'macos', 'android', 'androidtv', 'web', 'windows')),
  kind         text not null check (kind in ('crash', 'anr', 'error')),
  app_version  text check (app_version is null or length(app_version) <= 40),
  build        int check (build is null or build > 0),
  os_version   text check (os_version is null or length(os_version) <= 40),
  device_model text check (device_model is null or length(device_model) <= 60),
  message      text check (message is null or length(message) <= 500),
  stack        text check (stack is null or octet_length(stack) <= 16384),
  occurred_at  timestamptz not null,
  count        int not null default 1 check (count between 1 and 1000),
  account_hash text check (account_hash is null or account_hash ~ '^[0-9a-f]{32}$'),
  device_hash  text check (device_hash is null or device_hash ~ '^[0-9a-f]{32}$'),
  signed_in    boolean not null default false
);
create index if not exists crash_reports_sig_idx on public.crash_reports (signature, created_at desc);
create index if not exists crash_reports_created_idx on public.crash_reports (created_at);
create index if not exists crash_reports_platform_build_idx on public.crash_reports (platform, build);
alter table public.crash_reports enable row level security;
revoke all on public.crash_reports from anon, authenticated;

-- Eén rapport opslaan (p_report = het opgeschoonde rapport uit device-auth crash.ts). Terug {ok, id, group: new|regressed|known}.
create or replace function public.bingr_crash_report(p_report jsonb, p_account_hash text default null, p_device_hash text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.crash_groups%rowtype; v_sig text; v_build int; v_id bigint; v_state text := 'known'; v_at timestamptz;
begin
  if p_report is null or jsonb_typeof(p_report) <> 'object' then raise exception 'bad_report' using errcode = '22023'; end if;
  v_sig := p_report->>'signature';
  v_build := nullif(p_report->>'build', '')::int;
  v_at := coalesce(nullif(p_report->>'at', '')::timestamptz, now());
  insert into public.crash_reports (signature, platform, kind, app_version, build, os_version, device_model, message, stack,
                                    occurred_at, count, account_hash, device_hash, signed_in)
  values (v_sig, p_report->>'platform', p_report->>'kind', p_report->>'app_version', v_build, p_report->>'os_version',
          p_report->>'device_model', p_report->>'message', p_report->>'stack', v_at, coalesce((p_report->>'count')::int, 1),
          p_account_hash, p_device_hash, p_account_hash is not null)
  returning id into v_id;
  select * into g from public.crash_groups where signature = v_sig for update;
  if not found then
    insert into public.crash_groups (signature, kind, first_seen, last_seen, pending_notice)
    values (v_sig, p_report->>'kind', now(), now(), 'new')
    on conflict (signature) do update set last_seen = now(), updated_at = now();
    v_state := 'new';
  else
    -- opgelost in build N en nu een rapport van build >= N: teruggekomen (één keer melden tot het opnieuw opgelost is)
    if g.resolved_build is not null and v_build is not null and v_build >= g.resolved_build and g.regressed_at is null then
      update public.crash_groups set last_seen = now(), regressed_at = now(), pending_notice = 'regressed', updated_at = now()
       where signature = v_sig;
      v_state := 'regressed';
    else
      update public.crash_groups set last_seen = now(), updated_at = now() where signature = v_sig;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'group', v_state);
end $$;

-- Status van een groep: open | resolved | regressed
create or replace function public.bingr_crash_status(g public.crash_groups) returns text
language sql immutable as $$
  select case when g.resolved_build is null then 'open' when g.regressed_at is not null then 'regressed' else 'resolved' end
$$;

-- Beheer (functie admin, actie crashes): groepen met aantallen over de rapporten die aan het filter voldoen (platform, build,
-- status: open|resolved|regressed|all). Nieuwste eerst; max. p_limit (1..500). Ook de lijsten voor de filters.
create or replace function public.bingr_admin_crashes(p_platform text default null, p_build int default null,
                                                     p_status text default 'all', p_limit int default 200)
returns jsonb
language sql stable security definer set search_path = public as $$
  with r as (
    select * from public.crash_reports
     where (p_platform is null or platform = p_platform) and (p_build is null or build = p_build)
  ), agg as (
    select r.signature, count(*) as reports, sum(r.count) as occurrences, min(r.created_at) as first_seen, max(r.created_at) as last_seen,
           array_agg(distinct r.platform order by r.platform) as platforms,
           array_remove(array_agg(distinct r.build order by r.build), null) as builds,
           count(distinct r.device_hash) as devices, count(distinct r.account_hash) as accounts,
           (array_agg(r.message order by r.created_at desc))[1] as message,
           (array_agg(r.app_version order by r.created_at desc))[1] as app_version
      from r group by r.signature
  ), rows as (
    select a.*, g.kind, g.resolved_build, g.resolved_at, g.regressed_at, public.bingr_crash_status(g) as status,
           g.first_seen as group_first_seen
      from agg a join public.crash_groups g using (signature)
     where coalesce(p_status, 'all') = 'all' or public.bingr_crash_status(g) = p_status
     order by a.last_seen desc
     limit greatest(1, least(coalesce(p_limit, 200), 500))
  )
  select jsonb_build_object(
    'groups', coalesce((select jsonb_agg(jsonb_build_object(
        'signature', signature, 'kind', kind, 'reports', reports, 'occurrences', occurrences, 'platforms', to_jsonb(platforms),
        'builds', to_jsonb(builds), 'devices', devices, 'accounts', accounts, 'first_seen', least(first_seen, group_first_seen),
        'last_seen', last_seen, 'message', message, 'app_version', app_version, 'status', status, 'resolved_build', resolved_build,
        'resolved_at', resolved_at, 'regressed_at', regressed_at) order by last_seen desc) from rows), '[]'::jsonb),
    'platforms', coalesce((select jsonb_agg(distinct platform) from public.crash_reports), '[]'::jsonb),
    'builds', coalesce((select jsonb_agg(distinct build order by build desc) from public.crash_reports where build is not null), '[]'::jsonb),
    'totals', jsonb_build_object(
      'groups', (select count(*) from public.crash_groups),
      'open', (select count(*) from public.crash_groups g where public.bingr_crash_status(g) = 'open'),
      'regressed', (select count(*) from public.crash_groups g where public.bingr_crash_status(g) = 'regressed'),
      'reports_24h', (select count(*) from public.crash_reports where created_at > now() - interval '24 hours'))
  )
$$;

-- Details van één groep: de groep en de laatste p_limit (1..100) rapporten met stack (zelfde filters).
create or replace function public.bingr_admin_crash_detail(p_signature text, p_platform text default null, p_build int default null,
                                                          p_limit int default 20)
returns jsonb
language sql stable security definer set search_path = public as $$
  select case when g.signature is null then null else jsonb_build_object(
    'group', jsonb_build_object('signature', g.signature, 'kind', g.kind, 'first_seen', g.first_seen, 'last_seen', g.last_seen,
                                'status', public.bingr_crash_status(g), 'resolved_build', g.resolved_build, 'resolved_at', g.resolved_at,
                                'regressed_at', g.regressed_at),
    'reports', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'created_at', r.created_at, 'occurred_at', r.occurred_at, 'platform', r.platform, 'kind', r.kind,
        'app_version', r.app_version, 'build', r.build, 'os_version', r.os_version, 'device_model', r.device_model,
        'message', r.message, 'stack', r.stack, 'count', r.count, 'signed_in', r.signed_in) order by r.created_at desc)
      from (select * from public.crash_reports r
             where r.signature = g.signature and (p_platform is null or r.platform = p_platform) and (p_build is null or r.build = p_build)
             order by r.created_at desc limit greatest(1, least(coalesce(p_limit, 20), 100))) r), '[]'::jsonb)
  ) end
  from (select * from public.crash_groups where signature = p_signature) g
  right join (select 1) one on true
$$;

-- Markeren als opgelost in build N (p_build null = weer open). Terug de nieuwe status, of null als de groep niet bestaat.
create or replace function public.bingr_admin_crash_resolve(p_signature text, p_build int) returns text
language plpgsql security definer set search_path = public as $$
declare g public.crash_groups%rowtype;
begin
  if p_build is not null and p_build <= 0 then raise exception 'bad_build' using errcode = '22023'; end if;
  update public.crash_groups set resolved_build = p_build, resolved_at = case when p_build is null then null else now() end,
         regressed_at = null, pending_notice = case when pending_notice = 'regressed' then null else pending_notice end, updated_at = now()
   where signature = p_signature returning * into g;
  if not found then return null; end if;
  return public.bingr_crash_status(g);
end $$;

-- Pushmelding van het beheer (functie push, adminNotify): openstaande meldingen claimen (één keer). Terug een lijst
-- [{signature, kind, notice: new|regressed, resolved_build, platforms, reports}].
create or replace function public.bingr_crash_notices_claim(p_limit int default 20) returns jsonb
language plpgsql security definer set search_path = public as $$
declare out jsonb;
begin
  with pick as (
    select signature, pending_notice from public.crash_groups where pending_notice is not null
     order by updated_at limit greatest(1, least(coalesce(p_limit, 20), 100)) for update skip locked
  ), upd as (
    update public.crash_groups g set pending_notice = null from pick where g.signature = pick.signature
    returning g.signature, g.kind, g.resolved_build, pick.pending_notice
  )
  select coalesce(jsonb_agg(jsonb_build_object('signature', u.signature, 'kind', u.kind, 'notice', u.pending_notice,
           'resolved_build', u.resolved_build,
           'platforms', (select to_jsonb(array_agg(distinct platform order by platform)) from public.crash_reports r where r.signature = u.signature),
           'reports', (select count(*) from public.crash_reports r where r.signature = u.signature))), '[]'::jsonb)
    into out from upd u;
  return out;
end $$;

-- "Stoppen op dat apparaat" (#31): stream_stop met by_device_id van een ander apparaat van hetzelfde account zet hier een
-- markering, zodat stream_ping van het gestopte apparaat {stopped:true, reason:"stopped_remotely"} krijgt (nieuwe apps
-- starten dan niet vanzelf opnieuw). Een stream_start van dat apparaat haalt de markering weg. Max. 10 minuten geldig.
create table if not exists public.account_stream_stops (
  user_id    uuid not null references auth.users(id) on delete cascade,
  device_id  text not null,
  by_device  text,
  stopped_at timestamptz not null default now(),
  primary key (user_id, device_id)
);
alter table public.account_stream_stops enable row level security;
revoke all on public.account_stream_stops from anon, authenticated;

-- Opschonen (dagelijks, pg_cron bingr-crash-cleanup): crashrapporten na 90 dagen, groepen zonder rapporten die 90 dagen niet
-- gezien zijn, markeringen van "Stoppen op dat apparaat" na 1 dag. Terug het aantal verwijderde rapporten.
create or replace function public.bingr_crash_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.crash_reports where created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  delete from public.crash_groups g where g.last_seen < now() - interval '90 days'
     and not exists (select 1 from public.crash_reports r where r.signature = g.signature);
  delete from public.account_stream_stops where stopped_at < now() - interval '1 day';
  return n;
end $$;

revoke all on function public.bingr_crash_report(jsonb, text, text) from public, anon, authenticated;
revoke all on function public.bingr_admin_crashes(text, int, text, int) from public, anon, authenticated;
revoke all on function public.bingr_admin_crash_detail(text, text, int, int) from public, anon, authenticated;
revoke all on function public.bingr_admin_crash_resolve(text, int) from public, anon, authenticated;
revoke all on function public.bingr_crash_notices_claim(int) from public, anon, authenticated;
revoke all on function public.bingr_crash_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_crash_report(jsonb, text, text) to service_role;
grant execute on function public.bingr_admin_crashes(text, int, text, int) to service_role;
grant execute on function public.bingr_admin_crash_detail(text, text, int, int) to service_role;
grant execute on function public.bingr_admin_crash_resolve(text, int) to service_role;
grant execute on function public.bingr_crash_notices_claim(int) to service_role;
grant execute on function public.bingr_crash_cleanup() to service_role;
do $$ begin
  perform cron.schedule('bingr-crash-cleanup', '23 3 * * *', $cmd$ select public.bingr_crash_cleanup(); $cmd$);
exception when others then
  raise notice 'pg_cron niet beschikbaar (crashrapporten worden niet automatisch opgeschoond): %', sqlerrm;
end $$;
-- <<< unittest crash

-- Build 179 (docs/ACCOUNT.md, punten 9 en 10): cache van de functies ratings (MDBList, sleutel movie:<tmdb>/show:<tmdb>/
-- imdb:<id>, 7 dagen) en introdb (TheIntroDB, sleutel introdb:<tmdb>:<seizoen>:<aflevering>, 30 dagen, niet gevonden 1 dag).
-- Alleen de functies (service_role) lezen en schrijven; geen persoonsgegevens. Dagelijks opruimen (ouder dan 30 dagen).
create table if not exists public.ratings_cache (
  key        text primary key,
  body       jsonb not null default '{}'::jsonb,
  fetched_at timestamptz not null default now()
);
alter table public.ratings_cache enable row level security;
revoke all on public.ratings_cache from anon, authenticated;
create index if not exists ratings_cache_fetched_idx on public.ratings_cache (fetched_at);
create or replace function public.bingr_ratings_cache_cleanup() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.ratings_cache where fetched_at < now() - interval '31 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.bingr_ratings_cache_cleanup() from public, anon, authenticated;
grant execute on function public.bingr_ratings_cache_cleanup() to service_role;
do $$ begin
  perform cron.schedule('bingr-ratings-cache-cleanup', '41 3 * * *', $cmd$ select public.bingr_ratings_cache_cleanup(); $cmd$);
exception when others then
  raise notice 'pg_cron niet beschikbaar (ratings_cache wordt niet automatisch opgeschoond): %', sqlerrm;
end $$;

-- Build 201: verplichte update (docs/ACCOUNT.md, sectie "Build 201: verplichte update"). Instelling app_settings.app_update per
-- platformgroep (apple = ios, ipados, tvos, macos; android = android, androidtv), standaard UIT. De publieke functie app-update
-- leest ze (service role); het beheer zet ze met bingr_admin_app_update_get / _set. Geen persoonsgegevens.
-- >>> unittest app-update
insert into public.app_settings (key, value) values
  ('app_update', '{"apple": {"enabled": false, "min_build": 0, "url": null}, "android": {"enabled": false, "min_build": 0, "url": null}}'::jsonb)
on conflict (key) do nothing;

create or replace function public.bingr_admin_app_update_get() returns jsonb
language sql stable security definer set search_path = public as $$
  with v as (select coalesce((select value from public.app_settings where key = 'app_update'), '{}'::jsonb) as j)
  select jsonb_build_object(
    'apple', jsonb_build_object(
      'enabled', coalesce((j #>> '{apple,enabled}')::boolean, false),
      'min_build', coalesce((j #>> '{apple,min_build}')::int, 0),
      'url', nullif(j #>> '{apple,url}', '')),
    'android', jsonb_build_object(
      'enabled', coalesce((j #>> '{android,enabled}')::boolean, false),
      'min_build', coalesce((j #>> '{android,min_build}')::int, 0),
      'url', nullif(j #>> '{android,url}', '')))
  from v
$$;

create or replace function public.bingr_admin_app_update_set(p_group text, p_enabled boolean, p_min_build int, p_url text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u text := nullif(btrim(coalesce(p_url, '')), '');
begin
  if p_group is null or p_group not in ('apple', 'android') then raise exception 'bad_app_update_group' using errcode = '22023'; end if;
  if p_enabled is null then raise exception 'bad_app_update_enabled' using errcode = '22023'; end if;
  if p_min_build is null or p_min_build < 0 or p_min_build > 100000 then raise exception 'bad_app_update_min_build' using errcode = '22023'; end if;
  if u is not null and (length(u) > 500 or u !~ '^https://[^[:space:]]+$') then raise exception 'bad_app_update_url' using errcode = '22023'; end if;
  insert into public.app_settings (key, value, updated_at)
    values ('app_update', public.bingr_admin_app_update_get() || jsonb_build_object(p_group,
      jsonb_build_object('enabled', p_enabled, 'min_build', p_min_build, 'url', u)), now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  return public.bingr_admin_app_update_get();
end $$;

revoke all on function public.bingr_admin_app_update_get() from public, anon, authenticated;
revoke all on function public.bingr_admin_app_update_set(text, boolean, int, text) from public, anon, authenticated;
grant execute on function public.bingr_admin_app_update_get() to service_role;
grant execute on function public.bingr_admin_app_update_set(text, boolean, int, text) to service_role;
-- <<< unittest app-update

-- Build 226: BingrTV (eigen video's van Bingr op bingrtv.bingr.online). Alleen de functie bingrtv en de functie admin (bingr-beheer)
-- lezen en schrijven (service role); RLS aan, geen policies. In de database staat alleen het PAD van een bestand (nooit een
-- ondertekende link of de sleutel BINGRTV_KEY). bingrtv_events = anonieme afspeelsessies: geen account-id, e-mail of IP.
-- >>> unittest bingrtv
create table if not exists public.bingrtv_items (
  id            uuid primary key default gen_random_uuid(),
  title         text not null,
  description   text,
  video_path    text not null,
  cover_path    text not null,
  video_hd_path text,
  visible       boolean not null default true,
  sort          int not null default 100,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
alter table public.bingrtv_items enable row level security;
revoke all on public.bingrtv_items from anon, authenticated;
-- poster (2:3, optioneel, voor Series; cover blijft 16:9 voor Live TV)
alter table public.bingrtv_items add column if not exists poster_path text;
create index if not exists bingrtv_items_list_idx on public.bingrtv_items (sort, created_at desc);

-- Build 228: series met afleveringen. Een serie heeft een 16:9-cover en een optionele 2:3-poster; een video hoort bij hooguit één
-- serie (aflevering = seizoen + aflevering) en kiest waar hij komt: Live TV, Series of beide. Een serie verwijderen laat de video's
-- als losse video's staan (series_id null). Bestaande rijen: beide plekken aan, geen serie (gedrag als build 227).
create table if not exists public.bingrtv_series (
  id          uuid primary key default gen_random_uuid(),
  title       text not null,
  description text,
  cover_path  text not null,
  poster_path text,
  visible     boolean not null default true,
  sort        int not null default 100,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.bingrtv_series enable row level security;
revoke all on public.bingrtv_series from anon, authenticated;
alter table public.bingrtv_items add column if not exists series_id uuid references public.bingrtv_series(id) on delete set null;
alter table public.bingrtv_items add column if not exists season int not null default 1;
alter table public.bingrtv_items add column if not exists episode int not null default 1;
alter table public.bingrtv_items add column if not exists show_live boolean not null default true;
alter table public.bingrtv_items add column if not exists show_series boolean not null default true;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bingrtv_items_placement_chk' and conrelid = 'public.bingrtv_items'::regclass) then
    alter table public.bingrtv_items add constraint bingrtv_items_placement_chk check (show_live or show_series);
  end if;
end $$;
create index if not exists bingrtv_items_series_idx on public.bingrtv_items (series_id, season, episode);
create index if not exists bingrtv_series_list_idx on public.bingrtv_series (sort, created_at desc);

create table if not exists public.bingrtv_events (
  session    text primary key,
  item_id    uuid references public.bingrtv_items(id) on delete cascade,
  surface    text check (surface in ('live', 'series')),
  platform   text,
  device     text,
  seconds    int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.bingrtv_events enable row level security;
revoke all on public.bingrtv_events from anon, authenticated;
create index if not exists bingrtv_events_item_idx on public.bingrtv_events (item_id);
create index if not exists bingrtv_events_created_idx on public.bingrtv_events (created_at);

-- Upsert van een afspeelsessie: seconds = het maximum tot dan toe (een late of dubbele melding verlaagt nooit). Item, scherm,
-- platform en apparaat van de eerste melding blijven staan. Een onbekend item (FK) geeft false, de rest true.
create or replace function public.bingr_bingrtv_event(p_session text, p_item uuid, p_surface text, p_platform text, p_device text, p_seconds int)
returns boolean language plpgsql security definer set search_path = public as $$
declare s int := least(greatest(coalesce(p_seconds, 0), 0), 86400);
begin
  if p_session is null or length(p_session) < 8 or length(p_session) > 64 then raise exception 'bad_bingrtv_session' using errcode = '22023'; end if;
  if p_surface is null or p_surface not in ('live', 'series') then raise exception 'bad_bingrtv_surface' using errcode = '22023'; end if;
  insert into public.bingrtv_events (session, item_id, surface, platform, device, seconds)
    values (p_session, p_item, p_surface, left(p_platform, 20), left(p_device, 40), s)
  on conflict (session) do update
    set seconds = greatest(public.bingrtv_events.seconds, excluded.seconds), updated_at = now();
  return true;
exception when foreign_key_violation then
  return false;
end $$;

-- Totalen per item voor het beheer (lijst): sessies en kijktijd. Alleen aantallen.
create or replace function public.bingr_admin_bingrtv_totals()
returns table (item_id uuid, plays bigint, seconds bigint) language sql stable security definer set search_path = public as $$
  select e.item_id, count(*)::bigint, coalesce(sum(e.seconds), 0)::bigint from public.bingrtv_events e where e.item_id is not null group by e.item_id
$$;

revoke all on function public.bingr_bingrtv_event(text, uuid, text, text, text, int) from public, anon, authenticated;
revoke all on function public.bingr_admin_bingrtv_totals() from public, anon, authenticated;
grant execute on function public.bingr_bingrtv_event(text, uuid, text, text, text, int) to service_role;
grant execute on function public.bingr_admin_bingrtv_totals() to service_role;
-- <<< unittest bingrtv


-- ============================================================================================================
-- build 235: revisies voor account_state (Track-sync zonder verloren wijzigingen, docs/ACCOUNT.md "Build 235: revisies"),
-- en de planning van bingr_cleanup.
-- ============================================================================================================
-- `rev` telt bij elke schrijfactie op (ook van oudere code die rechtstreeks schrijft), dus elke wijziging is zichtbaar als
-- nieuwe revisie. Bestaande rijen beginnen op 1.
alter table public.account_state add column if not exists rev bigint not null default 1;
create or replace function public.bingr_state_bump() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then new.rev := 1; else new.rev := old.rev + 1; end if;
  return new;
end $$;
drop trigger if exists account_state_rev on public.account_state;
create trigger account_state_rev before insert or update on public.account_state
  for each row execute function public.bingr_state_bump();

-- Schrijven met compare-and-swap op `rev`, onder een slot per account en onderdeel. p_base_rev null = zonder controle (zoals
-- voorheen). Een sectie die niet bestaat heeft rev 0 (p_base_rev 0 = "alleen aanmaken"). Bij een afwijkende revisie: niets
-- schrijven en {ok:false, conflict:true, rev, data (versleuteld), updated_at} terug.
create or replace function public.bingr_state_put(p_user uuid, p_section text, p_data text, p_base_rev bigint, p_updated_at timestamptz)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cur record; v_rev bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended('bingr.state:' || p_user::text || ':' || p_section, 0));
  select rev, data, updated_at into cur from public.account_state where user_id = p_user and section = p_section;
  if p_base_rev is not null and coalesce(cur.rev, 0) <> p_base_rev then
    return jsonb_build_object('ok', false, 'conflict', true, 'rev', coalesce(cur.rev, 0), 'data', cur.data, 'updated_at', cur.updated_at);
  end if;
  insert into public.account_state (user_id, section, data, updated_at) values (p_user, p_section, p_data, p_updated_at)
    on conflict (user_id, section) do update set data = excluded.data, updated_at = excluded.updated_at
    returning rev into v_rev;
  return jsonb_build_object('ok', true, 'rev', v_rev, 'updated_at', p_updated_at);
end $$;
revoke all on function public.bingr_state_put(uuid, text, text, bigint, timestamptz) from public, anon, authenticated;
grant execute on function public.bingr_state_put(uuid, text, text, bigint, timestamptz) to service_role;

-- Planning van het opruimen (pg_cron, alleen SQL in de database, geen geheim): elke 10 minuten (de limiettellers in
-- rate_limits gaan 10 minuten na hun bucket weg). Vervangt het "bij toeval" (5-10 % van de aanvragen) in device-auth.
-- cron.schedule met dezelfde naam werkt de taak bij; zonder pg_cron alleen een melding.
do $$ begin
  perform cron.schedule('bingr-cleanup', '*/10 * * * *', $cmd$ select public.bingr_cleanup(); $cmd$);
exception when others then
  raise notice 'pg_cron niet beschikbaar (bingr_cleanup wordt niet automatisch gepland): %', sqlerrm;
end $$;
