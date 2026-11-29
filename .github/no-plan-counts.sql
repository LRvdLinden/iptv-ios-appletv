with a as (select u.id, public.bingr_admin_access(u.id) ->> 'access' as access, coalesce(u.raw_user_meta_data ->> 'lang', '') as lang,
             coalesce((select ac.country from public.account_country ac where ac.user_id = u.id), '') as country
        from auth.users u where u.email_confirmed_at is not null)
select count(*) filter (where access = 'free') as free_confirmed,
  count(*) filter (where access = 'free' and lang <> '') as free_with_lang,
  count(*) filter (where access = 'free' and lang = '' and upper(country) = 'NL') as free_nolang_country_nl,
  count(*) filter (where access = 'free' and lang = '' and country = '') as free_nolang_nocountry,
  count(*) filter (where access = 'free' and lang = '' and country <> '' and upper(country) <> 'NL') as free_nolang_other_country,
  count(*) filter (where access = 'free' and lang <> '' and lower(lang) not like 'nl%' and upper(country) = 'NL') as free_lang_nonnl_but_country_nl,
  count(*) filter (where access = 'free' and (lower(lang) like 'nl%' or (lang = '' and upper(country) = 'NL'))) as free_would_get_nl
from a
