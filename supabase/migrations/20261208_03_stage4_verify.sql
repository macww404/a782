-- A782 — 4-кезең: НАҚТЫ SQL-ден КЕЙІН тексеру. ТЕК ОҚИДЫ.
with fns(name) as (values ('a782_perm_keys'), ('a782_leader_can'), ('a782_require_perm'), ('a782_leader_perms_reset'), ('a782_leader_permissions'), ('a782_admin_set_leader_perms'), ('a782_admin_assign_leader'), ('a782_admin_account_by_telegram'), ('a782_admin_audit_recent'), ('a782_notify_leader'), ('a782_notifications_claim'), ('a782_notifications_result'), ('a782_admin_create_fixture'), ('a782_admin_reschedule_fixture'), ('a782_submit_fixture_report'), ('a782_fixture_review_refresh'), ('a782_integrity_guard'), ('a782_submit_fixture_evidence'), ('a782_admin_resolve_fixture'), ('a782_admin_set_fixture_video'), ('a782_admin_sanction_guild'), ('a782_admin_review_queue'), ('a782_owner_alerts_claim'), ('a782_guild_rating_history'), ('a782_admin_sanctions'), ('a782_request_fixture_time'), ('a782_admin_decide_time_request'), ('a782_admin_confirm_fixture'), ('a782_admin_cancel_fixture'), ('a782_enqueue_fixture_reminders'), ('a782_tournament_fixtures'), ('a782_admin_fixtures'), ('a782_bracket_round_name'), ('a782_admin_create_bracket'), ('a782_bracket_rounds'), ('a782_bracket_winner'), ('a782_bracket_loser'), ('a782_bracket_try_advance'), ('a782_admin_set_tournament_timing'), ('a782_tournament_meta'), ('a782_admin_record_match_once'), ('a782_admin_record_replay'), ('a782_media_orphans_enqueue'), ('a782_admin_correct_fixture')
), procs as (
  select p.* from pg_proc p join pg_namespace n on n.oid = p.pronamespace join fns f on f.name = p.proname where n.nspname = 'public'
), checks (name, expected, actual) as (
  select '44 жаңа функция бар', '44', (select count(*)::text from procs)
  union all select 'SECURITY DEFINER жоқ', '0', (select count(*)::text from procs where prosecdef)
  union all select 'search_path дәл бос мән', '0', (select count(*)::text from procs where coalesce(array_to_string(proconfig, ','), '') <> 'search_path=""')
  union all select 'anon/authenticated/PUBLIC EXECUTE құқығы жоқ', '0', (select count(*)::text from procs p
      where has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE')
         or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE'))
  union all select 'Жаңа кестелерде RLS қосулы (8)', '8', (select count(*)::text from pg_class where relrowsecurity and oid in (to_regclass('public.guild_leader_permissions'),
      to_regclass('public.a782_notifications'), to_regclass('public.tournament_fixtures'), to_regclass('public.fixture_reports'), to_regclass('public.fixture_time_requests'), to_regclass('public.tournament_brackets'),
      to_regclass('public.fixture_evidence'), to_regclass('public.guild_sanctions')))
  union all select 'Есеп/дәлел/жаза өзгертілмейді (3 триггер)', '3', (select count(*)::text from pg_trigger where not tgisinternal
      and tgname in ('fixture_reports_immutable', 'fixture_evidence_immutable', 'guild_sanctions_immutable'))
  union all select 'service_role дәлел мен жазаны өзгерте/өшіре алмайды', '0', (select count(*)::text from unnest(array['fixture_evidence', 'guild_sanctions']) t
      where has_table_privilege('service_role', 'public.' || t, 'UPDATE') or has_table_privilege('service_role', 'public.' || t, 'DELETE'))
  union all select 'anon/authenticated кесте құқығы жоқ', '-', (select coalesce(string_agg(t || ':' || r, ','), '-') from unnest(array['guild_leader_permissions','a782_notifications','tournament_fixtures','fixture_reports','fixture_time_requests','tournament_brackets','fixture_evidence','guild_sanctions']) t,
      unnest(array['anon','authenticated']) r where has_table_privilege(r, 'public.' || t, 'SELECT') or has_table_privilege(r, 'public.' || t, 'INSERT') or has_table_privilege(r, 'public.' || t, 'UPDATE'))
  union all select 'Бар функцияларда құқық тексерісі (7)', '7', (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'
      and p.proname in ('a782_update_guild_profile','a782_set_guild_media','a782_decide_application','a782_manage_member','a782_register_guild','a782_withdraw_registration','a782_set_roster')
      and p.prosrc like '%a782_require_perm%')
  union all select 'Қолмен матч: сұраныс кілті бірегей индексі', '1', (select count(*)::text from pg_indexes where schemaname = 'public' and indexname = 'tournament_matches_request_key')
  union all select 'Рейтинг беру шеттетілгенді шығарады', 'true', (select (prosrc like '%guild_sanctions%' and prosrc like '%not technical%')::text from pg_proc where proname = 'a782_admin_award_tournament_rating')
  union all select 'Басшы ауысқанда құқық тазалау триггері', '1', (select count(*)::text from pg_trigger where not tgisinternal and tgname = 'guild_members_leader_perms_reset')
  union all select 'Матч кестесі гильдиялары турнирмен бір ойында', '0', (select count(*)::text from public.tournament_fixtures f join public.guilds g on g.id in (f.guild_a, f.guild_b) where g.game <> f.game)
), marked as (
  select name, expected, actual, case when actual = expected then '✅' else '❌' end as ok from checks
)
select '— ҚОРЫТЫНДЫ —' as name, '' as expected, (select count(*) filter (where ok = '✅') || '/' || count(*) from marked) as actual,
       case when (select bool_and(ok = '✅') from marked) then '✅' else '❌' end as ok
union all select * from marked;
