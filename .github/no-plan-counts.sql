with p as (select coalesce((select value from public.app_settings where key = 'premium'), '{}'::jsonb) v),
a as (select u.id, public.bingr_admin_access(u.id) ->> 'access' as access, u.raw_user_meta_data ->> 'lang' as lang,
             (select ac.country from public.account_country ac where ac.user_id = u.id) as country, u.created_at, u.email_confirmed_at,
             (u.banned_until > now()) as banned,
             exists (select 1 from jsonb_array_elements_text(coalesce((select v -> 'test_users' from p), '[]'::jsonb)) t where t = lower(u.id::text)) as test
        from auth.users u)
select
  (select jsonb_object_agg(x.access, x.n) from (select access, count(*) n from a group by 1) x) as access_all,
  (select count(*) from a where access = 'no_plan' and email_confirmed_at is null) as no_plan_unconfirmed,
  (select count(*) from a where access = 'no_plan' and (banned or test)) as no_plan_banned_or_test,
  (select jsonb_object_agg(coalesce(nullif(x.lang, ''), '(leeg)'), x.n) from (select lang, count(*) n from a where access = 'no_plan' and email_confirmed_at is not null and not coalesce(banned, false) and not test and created_at < now() - interval '24 hours' group by 1) x) as due_by_lang,
  (select jsonb_object_agg(coalesce(x.country, '(onbekend)'), x.n) from (select country, count(*) n from a where access = 'no_plan' and email_confirmed_at is not null and not coalesce(banned, false) and not test and created_at < now() - interval '24 hours' group by 1) x) as due_by_country,
  (select count(*) from a where access = 'free' and email_confirmed_at is not null and not coalesce(banned, false) and not test) as free_confirmed_become_no_plan_at_existing_from,
  (select count(*) from a where access = 'free' and email_confirmed_at is not null and not coalesce(banned, false) and not test and lower(coalesce(lang, '')) like 'nl%') as free_nl_lang
