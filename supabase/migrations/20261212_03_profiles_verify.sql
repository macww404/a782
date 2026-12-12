-- R9 тексеру (тек оқу): нәтиже бағанында бәрі 'OK' болуы керек
select check_name, case when ok then 'OK' else 'FAIL' end as result from (
  select 'a782_player_profile бар' as check_name, to_regprocedure('public.a782_player_profile(uuid)') is not null as ok
  union all select 'a782_admin_set_player_name бар', to_regprocedure('public.a782_admin_set_player_name(uuid, uuid, text, text)') is not null
  union all select 'a782_public_avatar бар', to_regprocedure('public.a782_public_avatar(uuid)') is not null
  union all select 'anon/authenticated EXECUTE жоқ', not exists (
    select 1 from unnest(array['public.a782_player_profile(uuid)','public.a782_admin_set_player_name(uuid, uuid, text, text)',
                                'public.a782_public_avatar(uuid)','public.a782_guild_profile(text, uuid)']) f
     where has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute'))
  union all select 'search_path бос', not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('a782_player_profile','a782_admin_set_player_name','a782_public_avatar','a782_guild_profile')
       and not coalesce(array_to_string(p.proconfig, ',') like '%search_path=%', false))
  union all select 'SECURITY DEFINER жоқ', not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('a782_player_profile','a782_admin_set_player_name','a782_public_avatar') and p.prosecdef)
) x;
