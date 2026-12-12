-- Тек оқу: RLS және құқық аудиті (production-да SQL Editor-да қауіпсіз орындалады, ештеңе өзгертпейді)
select 'RLS өшік public кесте' as check, count(*)::text as value, '0' as expected
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity
union all
select 'anon/authenticated кесте құқығы', count(*)::text, '0'
  from information_schema.role_table_grants
 where table_schema = 'public' and grantee in ('anon', 'authenticated')
union all
select 'anon/authenticated EXECUTE (a782_*)', count(*)::text, '0'
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname like 'a782\_%'
   and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE'))
union all
select 'search_path бекітілмеген a782_* функция', count(*)::text, '0'
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname like 'a782\_%' and not coalesce(array_to_string(p.proconfig, ',') like '%search_path=%', false)
union all
select 'SECURITY DEFINER a782_* функция', count(*)::text, '0'
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname like 'a782\_%' and p.prosecdef
union all
select 'storage.objects: anon/authenticated/public жазу policy', count(*)::text, '0'
  from pg_policies
 where schemaname = 'storage' and tablename = 'objects' and cmd in ('INSERT', 'UPDATE', 'DELETE', 'ALL')
   and (roles && array['anon', 'authenticated', 'public']::name[]);
