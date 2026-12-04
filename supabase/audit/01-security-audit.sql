-- A782: Supabase қауіпсіздігін тексеру. ТЕК ОҚИДЫ — ештеңені өзгертпейді.

with tables as (
  select 'table'::text as kind, c.relname::text as name,
         'rls=' || c.relrowsecurity::text || ', force_rls=' || c.relforcerowsecurity::text ||
         ', type=' || c.relkind::text as detail
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm')
),
grants as (
  select 'grant'::text, table_name::text,
         grantee::text || ': ' || string_agg(privilege_type::text, ', ' order by privilege_type::text)
  from information_schema.role_table_grants
  where table_schema = 'public' and grantee in ('anon', 'authenticated', 'PUBLIC')
  group by table_name, grantee
),
policies as (
  select 'policy'::text, (tablename::text || '.' || policyname::text),
         'cmd=' || cmd::text || ', roles=' || array_to_string(roles, ',') ||
         ', using=' || coalesce(qual, '-') || ', check=' || coalesce(with_check, '-')
  from pg_policies
  where schemaname = 'public'
),
functions as (
  select 'function'::text,
         (p.proname::text || '(' || pg_get_function_identity_arguments(p.oid) || ')'),
         'security_definer=' || p.prosecdef::text ||
         ', anon_can_run=' || has_function_privilege('anon', p.oid, 'EXECUTE')::text ||
         ', authenticated_can_run=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')::text ||
         ', search_path=' || coalesce(array_to_string(p.proconfig, ';'), 'НЕ БЕКІТІЛМЕГЕН')
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
),
views as (
  select 'view'::text, viewname::text, 'owner=' || viewowner::text
  from pg_views
  where schemaname = 'public'
)
select * from tables
union all select * from grants
union all select * from policies
union all select * from functions
union all select * from views
order by 1, 2;
