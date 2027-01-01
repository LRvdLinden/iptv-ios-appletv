-- Minimale nabootsing van Supabase voor schema_full_test.sh (build 235): rollen, auth, storage en pg_cron, genoeg om heel
-- supabase/schema.sql in een lege, tijdelijke Postgres te laden (schema-controle zonder productie). Alleen voor tests; nooit
-- tegen de echte database draaien. Geen echte gegevens.
do $$ declare r text; begin
  foreach r in array array['anon','authenticated','service_role','supabase_auth_admin','authenticator'] loop
    if not exists (select 1 from pg_roles where rolname = r) then execute format('create role %I nologin', r); end if;
  end loop; end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key default gen_random_uuid(), email text, email_confirmed_at timestamptz, deleted_at timestamptz,
  banned_until timestamptz, raw_user_meta_data jsonb not null default '{}'::jsonb, raw_app_meta_data jsonb not null default '{}'::jsonb, created_at timestamptz not null default now(), last_sign_in_at timestamptz, confirmation_sent_at timestamptz, phone text, is_anonymous boolean default false);
create table if not exists auth.sessions (id uuid primary key default gen_random_uuid(), user_id uuid references auth.users(id) on delete cascade, created_at timestamptz default now(), updated_at timestamptz default now(), not_after timestamptz);
create table if not exists auth.identities (id uuid primary key default gen_random_uuid(), user_id uuid references auth.users(id) on delete cascade, provider text);
create table if not exists auth.refresh_tokens (id bigserial primary key, session_id uuid, user_id text);
create function auth.uid() returns uuid language sql as $$ select null::uuid $$;
create function auth.jwt() returns jsonb language sql as $$ select '{}'::jsonb $$;
create schema if not exists storage;
create schema if not exists extensions;
alter table auth.users add column if not exists encrypted_password text;
create table if not exists storage.buckets (id text primary key, name text, public boolean default false, file_size_limit bigint, allowed_mime_types text[]);
create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, owner uuid);
alter table storage.objects enable row level security;
create or replace function storage.foldername(name text) returns text[] language sql immutable as $$ select string_to_array(name, '/') $$;

-- pg_cron: schedule() legt de taak alleen vast (cron.job), zodat de test kan controleren dat een taak gepland wordt
create schema if not exists cron;
create table if not exists cron.job (jobid serial primary key, jobname text unique, schedule text, command text);
create or replace function cron.schedule(job_name text, schedule text, command text) returns bigint language plpgsql as $$
declare id bigint;
begin
  insert into cron.job (jobname, schedule, command) values (job_name, schedule, command)
    on conflict (jobname) do update set schedule = excluded.schedule, command = excluded.command returning jobid into id;
  return id;
end $$;
create or replace function cron.unschedule(job_name text) returns boolean language sql as $$ delete from cron.job where jobname = job_name returning true $$;
