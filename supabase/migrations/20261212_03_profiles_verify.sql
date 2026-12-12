-- R9 тексеру (тек оқу): нәтиже бағанында бәрі 'OK' болуы керек
select check_name, case when ok then 'OK' else 'FAIL' end as result from (
  select 'a782_player_profile бар' as check_name, to_regprocedure('public.a782_player_profile(uuid)') is not null as ok
  union all select 'a782_admin_set_player_name бар', to_regprocedure('public.a782_admin_set_player_name(uuid, uuid, text, text)') is not null
  union all select 'a782_set_member_title бар', to_regprocedure('public.a782_set_member_title(uuid, text, uuid, uuid, text)') is not null
  union all select 'a782_guild_member_sites бар', to_regprocedure('public.a782_guild_member_sites(text)') is not null
  union all select 'a782_guild_profile сайт кілтін шығармайды', pg_get_functiondef('public.a782_guild_profile(text, uuid)'::regprocedure) not like '%legacy_site_id%'
  union all select 'guild_members.title бағаны бар', exists (select 1 from information_schema.columns where table_schema='public' and table_name='guild_members' and column_name='title')
  union all select 'anon/authenticated EXECUTE жоқ', not exists (
    select 1 from unnest(array['public.a782_player_profile(uuid)','public.a782_admin_set_player_name(uuid, uuid, text, text)',
                                'public.a782_set_member_title(uuid, text, uuid, uuid, text)','public.a782_guild_profile(text, uuid)','public.a782_guild_member_sites(text)']) f
     where has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute'))
  union all select 'search_path бос', not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('a782_player_profile','a782_admin_set_player_name','a782_set_member_title','a782_guild_profile','a782_guild_member_sites')
       and not coalesce(array_to_string(p.proconfig, ',') like '%search_path=%', false))
  union all select 'SECURITY DEFINER жоқ', not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('a782_player_profile','a782_admin_set_player_name','a782_set_member_title','a782_guild_member_sites') and p.prosecdef)
) x;
