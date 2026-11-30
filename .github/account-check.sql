with u as (select id from auth.users where created_at >= '2026-11-26T20:40:00Z' and created_at < '2026-11-26T20:50:00Z'),
clean as (select 'sub'::text as t, (select jsonb_object_agg(k, v) from jsonb_each(to_jsonb(s)) as e(k, v) where k !~ '(user|customer|subscription_id|transaction|token|email|^id$|_id$)') as j from public.premium_subscriptions s where s.user_id in (select id from u)
  union all select 'trial', (select jsonb_object_agg(k, v) from jsonb_each(to_jsonb(p)) as e(k, v) where k !~ '(user|customer|subscription_id|transaction|token|email|^id$|_id$)') from public.premium_trials p where p.user_id in (select id from u))
select jsonb_build_object(
 'rows', (select jsonb_agg(jsonb_build_object('t', t, 'j', j)) from clean),
 'access', (select public.bingr_admin_access(id) from u limit 1),
 'all_subs', (select jsonb_agg(jsonb_build_object('provider', provider, 'status', status, 'plan', plan, 'mode', mode, 'trial', trial_until is not null, 'n', n)) from (select provider, status, plan, mode, trial_until, count(*) n from public.premium_subscriptions group by 1,2,3,4,5) x),
 'premium_settings', (select value from public.app_settings where key = 'premium')
) as r
