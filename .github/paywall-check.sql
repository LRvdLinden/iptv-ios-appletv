select
 (select coalesce(jsonb_object_agg(k, n), '{}') from (select coalesce(mode,'null')||'/'||status as k, count(*) n from public.premium_subscriptions group by 1) t) as abonnementen_mode_status,
 (select coalesce(jsonb_object_agg(k, n), '{}') from (select status as k, count(*) n from public.billing_purchases group by 1) t) as aankopen_status,
 (select value - 'test_users' from public.app_settings where key = 'premium') as premium_instellingen,
 (select value from public.app_settings where key = 'profiles_legacy') as profiles_legacy
