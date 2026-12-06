-- A782 — 5-кезең: НАҚТЫ SQL-ден КЕЙІН тексеру. ТЕК ОҚИДЫ (жеке деректер шығарылмайды, тек сандар).
with fns(name) as (values ('a782_site_tg'), ('a782_site_rev'), ('a782_site_link_account'), ('a782_site_put_session'), ('a782_site_export'), ('a782_site_load'), ('a782_site_commit'), ('a782_site_commit_fence'), ('a782_site_import')
), tbls(name) as (values ('site_users'), ('site_orders'), ('site_giveaways'), ('site_spin_receipts'), ('site_sessions'), ('site_settings'), ('site_commits'), ('site_import_manifest')
), procs as (
  select p.* from pg_proc p join pg_namespace n on n.oid = p.pronamespace join fns f on f.name = p.proname where n.nspname = 'public'
), checks (name, expected, actual) as (
  select '9 жаңа функция бар', '9', (select count(*)::text from procs)
  union all select '8 жаңа кесте бар', '8', (select count(*)::text from tbls where to_regclass('public.' || name) is not null)
  union all select 'SECURITY DEFINER жоқ', '0', (select count(*)::text from procs where prosecdef)
  union all select 'search_path дәл бос мән', '0', (select count(*)::text from procs where coalesce(array_to_string(proconfig, ','), '') <> 'search_path=""')
  union all select 'anon/authenticated/PUBLIC EXECUTE құқығы жоқ', '0', (select count(*)::text from procs p
      where has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE')
         or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE'))
  union all select 'Жаңа кестелерде RLS қосулы (8)', '8', (select count(*)::text from pg_class c join tbls t on c.oid = to_regclass('public.' || t.name) where c.relrowsecurity)
  union all select 'anon/authenticated кесте құқығы жоқ', '-', (select coalesce(string_agg(t.name || ':' || r, ','), '-') from tbls t, unnest(array['anon','authenticated']) r
      where has_table_privilege(r, 'public.' || t.name, 'SELECT') or has_table_privilege(r, 'public.' || t.name, 'INSERT') or has_table_privilege(r, 'public.' || t.name, 'UPDATE') or has_table_privilege(r, 'public.' || t.name, 'DELETE'))
  union all select 'service_role: пайдаланушы өшірілмейді, түбіртек/манифест өзгертілмейді', '0', (select count(*)::text from (values
      (has_table_privilege('service_role', 'public.site_users', 'DELETE')), (has_table_privilege('service_role', 'public.site_spin_receipts', 'UPDATE')),
      (has_table_privilege('service_role', 'public.site_spin_receipts', 'DELETE')), (has_table_privilege('service_role', 'public.site_import_manifest', 'UPDATE')),
      (has_table_privilege('service_role', 'public.site_import_manifest', 'DELETE'))) v(x) where x)
  union all select 'data:image тыйымы (5 кесте)', '5', (select count(*)::text from pg_constraint where contype = 'c' and pg_get_constraintdef(oid) like '%data:%'
      and conrelid in (to_regclass('public.site_users'), to_regclass('public.site_orders'), to_regclass('public.site_giveaways'), to_regclass('public.site_settings'), to_regclass('public.site_spin_receipts')))
  union all select 'Bucket site-media: ашық оқу, 1 МБ, PNG/JPEG/WebP', 'true|1048576|image/jpeg,image/png,image/webp', coalesce((select b.public::text || '|' || b.file_size_limit::text || '|' || (select string_agg(m, ',' order by m) from unnest(b.allowed_mime_types) m) from storage.buckets b where b.id = 'site-media'), 'bucket жоқ')
  union all select 'storage.objects: anon/authenticated үшін жазу policy жоқ (кез келген bucket)', '0', (select count(*)::text from pg_policies where schemaname = 'storage' and tablename = 'objects'
      and cmd in ('INSERT', 'UPDATE', 'DELETE', 'ALL') and (roles && array['anon', 'authenticated', 'public']::name[]))
  union all select 'Identity тізбектері: anon/authenticated құқығы жоқ', '0', (select count(*)::text from unnest(array['public.site_users_seq_seq', 'public.site_orders_seq_seq', 'public.site_giveaways_seq_seq']) q, unnest(array['anon', 'authenticated']) r
      where has_sequence_privilege(r, q, 'USAGE') or has_sequence_privilege(r, q, 'SELECT') or has_sequence_privilege(r, q, 'UPDATE'))
  union all select 'Импорт манифесі: 0 не 1 жол', 'true', (select (count(*) <= 1)::text from public.site_import_manifest)
  union all select 'Импорт болса: сайт пайдаланушылары саны манифестпен сәйкес не көп', 'true', (select (not exists (select 1 from public.site_import_manifest)
      or (select count(*) from public.site_users) >= (select (counts ->> 'users')::int from public.site_import_manifest))::text)
  union all select 'Әр сайт пайдаланушысы accounts-та, legacy id сәйкес', '0', (select count(*)::text from public.site_users s join public.accounts a on a.id = s.account_id where a.legacy_site_id is distinct from s.legacy_id)
  union all select 'Ескі (импортталған) сессия жоқ: мерзімі өткендер ғана тазаланады', 'true', (select (count(*) filter (where expires_at < now() - interval '2 days') = 0)::text from public.site_sessions)
), marked as (
  select name, expected, actual, case when actual = expected then '✅' else '❌' end as ok from checks
)
select '— ҚОРЫТЫНДЫ —' as name, '' as expected, (select count(*) filter (where ok = '✅') || '/' || count(*) from marked) as actual,
       case when (select bool_and(ok = '✅') from marked) then '✅' else '❌' end as ok
union all select * from marked;
