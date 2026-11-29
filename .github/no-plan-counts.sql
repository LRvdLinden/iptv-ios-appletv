with p as (select coalesce((select value from public.app_settings where key = 'premium'), '{}'::jsonb) v),
cand as (
  select u.id, u.created_at, u.raw_user_meta_data ->> 'lang' as lang,
         (select ac.country from public.account_country ac where ac.user_id = u.id) as country
    from auth.users u, p
   where u.email is not null and u.email_confirmed_at is not null and u.deleted_at is null
     and (u.banned_until is null or u.banned_until <= now())
     and not exists (select 1 from public.account_blocks k where k.user_id = u.id and k.lifted_at is null and (k.until is null or k.until > now()))
     and not (coalesce(p.v -> 'test_users', '[]'::jsonb) ? lower(u.id::text))
     and (public.bingr_admin_access(u.id) ->> 'access') = 'no_plan'
), s as (
  select c.*, (select min(case when c.created_at >= nf then c.created_at when ex is not null and now() >= ex then ex end)
                 from (select nullif(p.v ->> case when g.gr = 'apple' then 'new_from_apple' else 'new_from_web' end, '')::timestamptz as nf,
                              nullif(p.v ->> 'existing_from', '')::timestamptz as ex
                         from p, (select distinct case when lower(btrim(coalesce(d.platform, ''))) ~ '^(iphone|ios|ipad|ipados|apple ?tv|tvos|mac|macos|mac catalyst)$' then 'apple' else 'other' end as gr
                                    from public.account_devices d where d.user_id = c.id
                                  union select 'other' where not exists (select 1 from public.account_devices d where d.user_id = c.id)) g) q
                where nf is not null and now() >= nf) as since
    from cand c
)
select
  (select count(*) from auth.users) as users_total,
  (select count(*) from cand) as no_plan_confirmed,
  count(*) filter (where since is null) as since_null,
  count(*) filter (where since > now() - interval '24 hours') as st_new,
  count(*) filter (where since <= now() - interval '24 hours' and since > now() - interval '48 hours') as st_24_48h,
  count(*) filter (where since <= now() - interval '48 hours' and since > now() - interval '7 days') as st_2_7d,
  count(*) filter (where since <= now() - interval '7 days') as st_over_7d,
  count(*) filter (where since <= now() - interval '24 hours') as mail1_due,
  count(*) filter (where since <= now() - interval '24 hours' and lower(coalesce(lang, '')) like 'nl%') as mail1_due_nl_lang,
  count(*) filter (where since <= now() - interval '24 hours' and coalesce(lang, '') = '' and upper(coalesce(country, '')) = 'NL') as mail1_due_nl_country,
  count(*) filter (where since <= now() - interval '24 hours' and coalesce(lang, '') = '' and coalesce(country, '') = '') as mail1_due_no_lang_no_country,
  count(*) filter (where created_at < (select coalesce(nullif(least(nullif(v ->> 'new_from_web', '')::timestamptz, nullif(v ->> 'new_from_apple', '')::timestamptz), null), now()) from p)) as created_before_new_from,
  (select to_jsonb(p.v) - 'prices' - 'stripe_prices' - 'stripe_portal' - 'test_users' from p) as premium_settings
from s
