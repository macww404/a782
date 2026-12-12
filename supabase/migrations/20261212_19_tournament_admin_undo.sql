-- R10 кері қайтару: жаңа функциялар мен триггерлер өшеді, еске салу функциясы бұрынғы күйге келеді.
-- НАЗАР: tournaments.paused_at / pause_reason бағандары өшеді — тоқтатылған турнир бірден «жүріп жатқан» болады.
-- Матчтар, нәтижелер, аудит жазбалары сақталады (бұл әрекеттер жасаған өзгерістер кері айналмайды).
begin;
drop function if exists public.a782_admin_pause_state(uuid[]);
drop function if exists public.a782_admin_pause_tournament(uuid, uuid, boolean, text);
drop function if exists public.a782_admin_reopen_fixture(uuid, uuid, text);
drop function if exists public.a782_admin_set_fixture_time(uuid, uuid, timestamptz, text);
drop function if exists public.a782_admin_swap_fixture_guilds(uuid, uuid, uuid, uuid, uuid, text);
drop function if exists public.a782_admin_replace_fixture_guild(uuid, uuid, uuid, uuid, text);
drop function if exists public.a782_admin_forfeit_fixture(uuid, uuid, uuid, text);
drop function if exists public.a782_bracket_guild_busy(uuid, uuid);
drop function if exists public.a782_admin_recreate_fixture(uuid, uuid, uuid, uuid);
drop function if exists public.a782_admin_drop_fixture(uuid, uuid);
drop function if exists public.a782_admin_lock_fixture(uuid);
drop function if exists public.a782_admin_reason(text);
drop trigger if exists fixture_reports_paused on public.fixture_reports;
drop trigger if exists fixture_evidence_paused on public.fixture_evidence;
drop trigger if exists fixture_time_requests_paused on public.fixture_time_requests;
drop function if exists public.a782_paused_guard();
alter table public.tournaments drop constraint if exists tournaments_pause_reason, drop column if exists paused_at, drop column if exists pause_reason;
-- Жүйе: алдағы 60 минуттағы матчтар туралы бір рет ескерту (бот мерзімді шақырады)
create or replace function public.a782_enqueue_fixture_reminders(p_minutes integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  f record;
  n int := 0;
begin
  if p_minutes is null or p_minutes not between 5 and 1440 then raise exception 'Минут 5–1440' using errcode = '22023'; end if;
  for f in
    update public.tournament_fixtures fx set reminded_at = now()
      from public.tournaments t
     where t.id = fx.tournament_id and t.status = 'ongoing' and fx.status = 'scheduled' and fx.reminded_at is null
       and fx.scheduled_at between now() and now() + make_interval(mins => p_minutes)
    returning fx.*, t.title
  loop
    perform public.a782_notify_leader(f.guild_a, 'fixture.soon', jsonb_build_object('tournament', f.title, 'opponent', (select name from public.guilds where id = f.guild_b), 'at', f.scheduled_at));
    perform public.a782_notify_leader(f.guild_b, 'fixture.soon', jsonb_build_object('tournament', f.title, 'opponent', (select name from public.guilds where id = f.guild_a), 'at', f.scheduled_at));
    n := n + 1;
  end loop;
  return n;
end;
$$;
revoke all on function public.a782_enqueue_fixture_reminders(integer) from public, anon, authenticated;
grant execute on function public.a782_enqueue_fixture_reminders(integer) to service_role;
commit;
