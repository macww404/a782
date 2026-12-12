-- R10 тексеру: тек оқиды. Барлық жол «OK» болуы керек.
with fns(sig) as (values
  ('public.a782_admin_forfeit_fixture(uuid, uuid, uuid, text)'), ('public.a782_admin_replace_fixture_guild(uuid, uuid, uuid, uuid, text)'),
  ('public.a782_admin_swap_fixture_guilds(uuid, uuid, uuid, uuid, uuid, text)'), ('public.a782_admin_set_fixture_time(uuid, uuid, timestamptz, text)'),
  ('public.a782_admin_reopen_fixture(uuid, uuid, text)'), ('public.a782_admin_pause_tournament(uuid, uuid, boolean, text)'),
  ('public.a782_admin_reason(text)'), ('public.a782_admin_lock_fixture(uuid)'), ('public.a782_admin_drop_fixture(uuid, uuid)'),
  ('public.a782_admin_recreate_fixture(uuid, uuid, uuid, uuid)'), ('public.a782_bracket_guild_busy(uuid, uuid)'), ('public.a782_paused_guard()'), ('public.a782_admin_pause_state(uuid[])'))
select 'Функциялар бар (13)' as check, case when count(*) filter (where to_regprocedure(sig) is not null) = 13 then 'OK' else 'FAIL' end from fns
union all select 'anon/authenticated EXECUTE жоқ', case when count(*) = 0 then 'OK' else 'FAIL' end from fns
  where has_function_privilege('anon', sig::regprocedure, 'execute') or has_function_privilege('authenticated', sig::regprocedure, 'execute')
union all select 'search_path бекітілген, SECURITY DEFINER жоқ', case when count(*) = 0 then 'OK' else 'FAIL' end
  from fns join pg_proc p on p.oid = sig::regprocedure where p.prosecdef or not coalesce(p.proconfig::text like '%search_path=%', false)
union all select 'paused_at / pause_reason бағандары', case when count(*) = 2 then 'OK' else 'FAIL' end
  from information_schema.columns where table_schema = 'public' and table_name = 'tournaments' and column_name in ('paused_at', 'pause_reason')
union all select 'Тоқтату триггерлері (3)', case when count(*) = 3 then 'OK' else 'FAIL' end
  from pg_trigger where tgname in ('fixture_reports_paused', 'fixture_evidence_paused', 'fixture_time_requests_paused') and not tgisinternal
union all select 'Еске салу тоқтатуды ескереді', case when pg_get_functiondef('public.a782_enqueue_fixture_reminders(integer)'::regprocedure) like '%paused_at is null%' then 'OK' else 'FAIL' end;
