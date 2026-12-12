-- R9 кері қайтару: жаңа функцияларды өшіреді, a782_guild_profile-ді stage2 нұсқасына қайтарады.
-- НАЗАР: guild_members.title бағаны өшіріледі — басшылар қойған атақтар жоғалады (рөлдер мен мүшелер сақталады).
begin;
drop function if exists public.a782_admin_set_player_name(uuid, uuid, text, text);
drop function if exists public.a782_player_profile(uuid);
drop function if exists public.a782_guild_member_sites(text);
drop function if exists public.a782_set_member_title(uuid, text, uuid, uuid, text);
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
      select jsonb_agg(jsonb_build_object('name', acc.display_name, 'role', m.role, 'joined_at', m.joined_at)
                       order by case m.role when 'leader' then 0 when 'deputy' then 1 else 2 end, m.joined_at)
        from public.guild_members m join public.accounts acc on acc.id = m.account_id
       where m.guild_id = g.id and m.left_at is null), '[]'::jsonb),
    'tournaments', coalesce((
      select jsonb_agg(jsonb_build_object('title', t.title, 'slug', t.slug, 'starts_at', t.starts_at,
                                          'status', t.status, 'place', res.place) order by t.starts_at desc)
        from public.tournament_registrations r
        join public.tournaments t on t.id = r.tournament_id
        left join public.tournament_results res on res.tournament_id = r.tournament_id and res.guild_id = r.guild_id
       where r.guild_id = g.id and r.status = 'approved' and t.status <> 'draft'), '[]'::jsonb),  -- жоба турнир жария емес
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
revoke all on function public.a782_guild_profile(text, uuid) from public, anon, authenticated;
grant execute on function public.a782_guild_profile(text, uuid) to service_role;
alter table public.guild_members drop column if exists title;
commit;
