-- R9: Guild & Player Profiles. ЖАҢА КЕСТЕ ЖОҚ.
-- 0) guild_members.title — басшы қоятын көрінетін атақ (міндетті емес). Рөл/құқық (leader/deputy/member) өзгермейді.
-- 1) a782_guild_profile: мүшеге ашық идентификатор (accounts.id) және атақ. Telegram ID, email, сайт кілті шықпайды:
--    бұрынғы сервер коды бұл жауапты сол қалпында сыртқа береді (миграция мен deploy арасында да қауіпсіз болуы керек).
--    Сайт аккаунты кілттері бөлек, тек жаңа код шақыратын a782_guild_member_sites арқылы оқылады.
-- 2) a782_player_profile: ойыншының ашық профилі (тек оқу).
-- 3) a782_admin_set_player_name: тек Owner (сервер PIN арқылы тексереді), audit_log-қа жазылады.
-- 4) a782_set_member_title: Owner не осы гильдияның басшысы ('members' құқығы), audit_log-қа жазылады.
-- Бот пайдаланатын функциялар өзгермейді.
-- Кері қайтару: 20261212_99_profiles_undo.sql
begin;

do $$
begin
  if to_regprocedure('public.a782_guild_profile(text, uuid)') is null
     or to_regprocedure('public.a782_require_perm(uuid, uuid, text, text)') is null
     or to_regclass('public.tournament_roster') is null then
    raise exception 'ТОҚТАДЫ: алдыңғы миграциялар (stage2, stage4) жоқ';
  end if;
  if to_regprocedure('public.a782_player_profile(uuid)') is not null then
    raise exception 'ТОҚТАДЫ: бұл миграция бұрын орындалған';
  end if;
end $$;

-- ---------- 0. Мүше атағы ----------
alter table public.guild_members add column title text
  check (title is null or (length(btrim(title)) between 1 and 24 and title !~ '[[:cntrl:]<>]'));

-- ---------- 1. Гильдия профилі (мүшеге id + avatar) ----------
create or replace function public.a782_guild_profile(p_slug text, p_viewer uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', g.id, 'slug', g.slug, 'name', g.name, 'game', g.game, 'description', g.description,
    'logo_url', g.logo_url, 'banner_url', g.banner_url, 'accent_color', g.accent_color,
    'telegram_url', g.telegram_url, 'status', g.status,
    'suspended_reason', g.suspended_reason, 'suspended_until', g.suspended_until,
    'in_alliance', exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null),
    'joined_alliance_at', (select min(a.joined_at) from public.guild_alliance_memberships a where a.guild_id = g.id),
    'points', (select coalesce(sum(e.points), 0) from public.rating_events e where e.guild_id = g.id),
    'members', coalesce((
      select jsonb_agg(jsonb_build_object('id', acc.id, 'name', acc.display_name, 'role', m.role, 'title', m.title,
                                          'joined_at', m.joined_at)
                       order by case m.role when 'leader' then 0 when 'deputy' then 1 else 2 end, m.joined_at)
        from public.guild_members m join public.accounts acc on acc.id = m.account_id
       where m.guild_id = g.id and m.left_at is null), '[]'::jsonb),
    'tournaments', coalesce((
      select jsonb_agg(jsonb_build_object('title', t.title, 'slug', t.slug, 'starts_at', t.starts_at,
                                          'status', t.status, 'place', res.place) order by t.starts_at desc)
        from public.tournament_registrations r
        join public.tournaments t on t.id = r.tournament_id
        left join public.tournament_results res on res.tournament_id = r.tournament_id and res.guild_id = r.guild_id
       where r.guild_id = g.id and r.status = 'approved' and t.status <> 'draft'), '[]'::jsonb),
    'viewer', case when p_viewer is null then null else jsonb_build_object(
      'role', (select m.role from public.guild_members m
                where m.guild_id = g.id and m.account_id = p_viewer and m.left_at is null),
      'pending_application', (select a.id from public.guild_applications a
                               where a.guild_id = g.id and a.account_id = p_viewer and a.status = 'pending'),
      'in_other_guild_same_game', exists (select 1 from public.guild_members m
                                           where m.account_id = p_viewer and m.left_at is null and m.guild_id <> g.id
                                             and lower(btrim(m.game)) = lower(btrim(g.game)))) end
  )
  from public.guilds g
  where g.slug = p_slug and g.status in ('active', 'suspended');
$$;

-- ---------- 1а. Гильдия мүшелерінің сайт кілттері: {accounts.id: сайт кілті} (тек сервер ішінде) ----------
create function public.a782_guild_member_sites(p_slug text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(acc.id, acc.legacy_site_id), '{}'::jsonb)
    from public.guilds g
    join public.guild_members m on m.guild_id = g.id and m.left_at is null
    join public.accounts acc on acc.id = m.account_id
   where g.slug = p_slug and g.status in ('active', 'suspended') and acc.legacy_site_id is not null;
$$;

-- ---------- 2. Ойыншы профилі ----------
create function public.a782_player_profile(p_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with tours as (
    select t.slug, t.title, t.game, t.status, t.starts_at, g.slug as guild_slug, g.name as guild_name,
           ro.slot, res.place
      from public.tournament_roster ro
      join public.tournaments t on t.id = ro.tournament_id
      join public.guilds g on g.id = ro.guild_id
      join public.tournament_registrations r on r.id = ro.registration_id and r.status = 'approved'
      left join public.tournament_results res on res.tournament_id = ro.tournament_id and res.guild_id = ro.guild_id
     where ro.account_id = p_id and ro.removed_at is null and t.status <> 'draft'
       and g.status in ('active', 'suspended')
  )
  select jsonb_build_object(
    'id', a.id, 'name', a.display_name, '_site', a.legacy_site_id, 'since', a.created_at,
    'guilds', coalesce((
      select jsonb_agg(jsonb_build_object('slug', g.slug, 'name', g.name, 'game', g.game, 'role', m.role, 'title', m.title,
                                          'logo_url', g.logo_url, 'joined_at', m.joined_at) order by m.joined_at)
        from public.guild_members m join public.guilds g on g.id = m.guild_id
       where m.account_id = a.id and m.left_at is null and g.status in ('active', 'suspended')), '[]'::jsonb),
    'history', coalesce((
      select jsonb_agg(jsonb_build_object('slug', g.slug, 'name', g.name, 'game', g.game, 'role', m.role,
                                          'joined_at', m.joined_at, 'left_at', m.left_at) order by m.left_at desc)
        from public.guild_members m join public.guilds g on g.id = m.guild_id
       where m.account_id = a.id and m.left_at is not null and g.status in ('active', 'suspended')), '[]'::jsonb),
    'tournaments', coalesce((select jsonb_agg(to_jsonb(x) order by x.starts_at desc) from tours x), '[]'::jsonb),
    'stats', jsonb_build_object(
      'tournaments', (select count(*) from tours),
      'finished', (select count(*) from tours where status = 'finished'),
      'wins', (select count(*) from tours where place = 1),
      'podiums', (select count(*) from tours where place between 1 and 3),
      'best_place', (select min(place) from tours))
  )
  from public.accounts a
  where a.id = p_id and a.status = 'active';
$$;

-- ---------- 3. Owner: ойыншы атын түзету ----------
create function public.a782_admin_set_player_name(p_actor uuid, p_account uuid, p_name text, p_reason text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_old text;
  v_legacy text;
  v_name text := btrim(coalesce(p_name, ''));
begin
  if length(v_name) not between 1 and 40 then
    raise exception 'Аты 1–40 таңба болуы керек' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_reason, ''))) not between 3 and 300 then
    raise exception 'Себеп міндетті' using errcode = '22023';
  end if;
  select display_name, legacy_site_id into v_old, v_legacy from public.accounts where id = p_account for update;
  if not found then
    raise exception 'Ойыншы табылмады' using errcode = 'P0002';
  end if;
  update public.accounts set display_name = v_name, updated_at = now() where id = p_account;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'player.rename', 'account', p_account::text,
          jsonb_build_object('from', v_old, 'to', v_name, 'reason', btrim(p_reason)));
  return jsonb_build_object('id', p_account, 'name', v_name, 'legacy_site_id', v_legacy);
end;
$$;

-- ---------- 4. Мүше атағы: Owner не басшы ----------
create function public.a782_set_member_title(p_actor uuid, p_actor_kind text, p_guild uuid, p_target uuid, p_title text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_title text := nullif(btrim(coalesce(p_title, '')), '');
  v_old text;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'members');
  select title into v_old from public.guild_members
   where guild_id = p_guild and account_id = p_target and left_at is null for update;
  if not found then
    raise exception 'Мүше табылмады' using errcode = 'P0002';
  end if;
  update public.guild_members set title = v_title where guild_id = p_guild and account_id = p_target and left_at is null;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.member_title', 'guild', p_guild::text,
          jsonb_build_object('account', p_target, 'from', v_old, 'to', v_title));
end;
$$;

-- ---------- 5. Рұқсат: тек service_role ----------
do $$
declare fn text;
begin
  foreach fn in array array['public.a782_guild_profile(text, uuid)', 'public.a782_guild_member_sites(text)', 'public.a782_player_profile(uuid)',
                            'public.a782_admin_set_player_name(uuid, uuid, text, text)',
                            'public.a782_set_member_title(uuid, text, uuid, uuid, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', fn);
    execute format('grant execute on function %s to service_role', fn);
  end loop;
end $$;

commit;
