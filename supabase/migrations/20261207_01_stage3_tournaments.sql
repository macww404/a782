-- =====================================================================
-- A782 DIGITAL — 3-кезең: турнирлер және ойын бойынша тәуелсіз рейтинг (SQL)
-- Талап: 1- және 2-кезең қолданылған. Барлық функция SECURITY INVOKER, search_path = '', тек service_role.
-- Негізгі ереже: әр ойынның гильдиялары, турнирлері және рейтингі бөлек. Ойын сәйкестігі FK деңгейінде бекітілген.
-- Турнирге қатысу тегін: төлем бағаны жоқ және қосылмайды.
-- Рейтинг формуласы иесі бекітпейінше ұпай берілмейді (тек нұсқа сақталады).
-- =====================================================================
begin;

do $$
begin
  if to_regclass('public.games') is null then
    raise exception '2-кезең қолданылмаған (games кестесі жоқ)' using errcode = '55000';
  end if;
  if to_regclass('public.rating_formulas') is not null then
    raise exception '3-кезең бұрыннан қолданылған' using errcode = '42710';
  end if;
end $$;

-- ---------- 1. Гильдия мен турнирдің ойыны өзгермейді (тек ойынның атауы өзгергенде каскад) ----------
create or replace function public.a782_game_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Ескі атау тізімде әлі бар болса — бұл басқа ойынға көшіру әрекеті (тыйым). Жоқ болса — ойын атауы өзгерді (каскад).
  if new.game is distinct from old.game and exists (select 1 from public.games x where x.name = old.game) then
    raise exception 'Ойынды өзгертуге болмайды: мүшелік, турнир және рейтинг ойынға байланған' using errcode = '23514';
  end if;
  return new;
end;
$$;
create trigger guilds_game_immutable before update of game on public.guilds
  for each row execute function public.a782_game_immutable();
create trigger tournaments_game_immutable before update of game on public.tournaments
  for each row execute function public.a782_game_immutable();

-- ---------- 2. Турнир баптаулары: құрам шектері ----------
alter table public.tournaments
  add column roster_min integer not null default 1 check (roster_min between 1 and 50),
  add column roster_max integer not null default 5 check (roster_max between 1 and 50),
  add column substitutes_max integer not null default 2 check (substitutes_max between 0 and 20),
  add constraint tournaments_roster_range check (roster_min <= roster_max);

-- ---------- 3. Нәтиже мен рейтинг оқиғасы ойынға байланады (басқа ойынның гильдиясы кіре алмайды) ----------
alter table public.tournament_results add column game text;
update public.tournament_results r set game = t.game from public.tournaments t where t.id = r.tournament_id;
do $$
begin
  if exists (select 1 from public.tournament_results r join public.guilds g on g.id = r.guild_id where g.game <> r.game) then
    raise exception 'Бар нәтижелерде басқа ойынның гильдиясы бар: қолмен тексеріңіз' using errcode = '23514';
  end if;
end $$;
alter table public.tournament_results
  alter column game set not null,
  add constraint tournament_results_tournament_game_fkey foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  add constraint tournament_results_guild_game_fkey foreign key (guild_id, game) references public.guilds (id, game) on update cascade on delete restrict;
create unique index tournament_results_place_key on public.tournament_results (tournament_id, place);

create table public.rating_formulas (
  id           bigint generated always as identity primary key,
  game         text not null references public.games (name) on update cascade on delete restrict,
  version      integer not null check (version >= 1),
  config       jsonb not null,
  note         text not null default '' check (length(note) <= 500),
  status       text not null default 'draft' check (status in ('draft', 'approved', 'retired')),
  created_at   timestamptz not null default now(),
  approved_at  timestamptz,
  unique (game, version),
  unique (id, game),
  check ((status = 'draft') = (approved_at is null))
);
create unique index rating_formulas_one_approved_key on public.rating_formulas (game) where status = 'approved';

create table public.tournament_awards (
  tournament_id uuid primary key,
  game          text not null,
  formula_id    bigint not null,
  events        integer not null check (events >= 0),
  awarded_by    uuid references public.accounts (id) on delete restrict,
  awarded_at    timestamptz not null default now(),
  foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  foreign key (formula_id, game) references public.rating_formulas (id, game) on update cascade on delete restrict
);

alter table public.rating_events add column game text, add column formula_id bigint;
lock table public.rating_events in access exclusive mode;
alter table public.rating_events disable trigger rating_events_append_only;
update public.rating_events e set game = g.game from public.guilds g where g.id = e.guild_id;
alter table public.rating_events enable trigger rating_events_append_only;
do $$
begin
  if exists (select 1 from public.rating_events e join public.tournaments t on t.id = e.tournament_id where t.game <> e.game) then
    raise exception 'Бар рейтинг оқиғаларында турнир мен гильдияның ойыны әртүрлі: қолмен тексеріңіз' using errcode = '23514';
  end if;
end $$;
alter table public.rating_events
  alter column game set not null,
  add constraint rating_events_guild_game_fkey foreign key (guild_id, game) references public.guilds (id, game) on update cascade on delete restrict,
  add constraint rating_events_tournament_game_fkey foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  add constraint rating_events_formula_game_fkey foreign key (formula_id, game) references public.rating_formulas (id, game) on update cascade on delete restrict;
create index rating_events_game_idx on public.rating_events (game, created_at);

-- Матчтар: гильдия мен турнир бір ойында (composite FK)
create table public.tournament_matches (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null,
  game           text not null,
  guild_a        uuid not null,
  guild_b        uuid not null,
  score_a        integer not null check (score_a between 0 and 999),
  score_b        integer not null check (score_b between 0 and 999),
  round          text not null default '' check (length(round) <= 60),
  recorded_by    uuid references public.accounts (id) on delete restrict,
  recorded_at    timestamptz not null default now(),
  check (guild_a <> guild_b),
  foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  foreign key (guild_a, game) references public.guilds (id, game) on update cascade on delete restrict,
  foreign key (guild_b, game) references public.guilds (id, game) on update cascade on delete restrict
);
create index tournament_matches_tournament_idx on public.tournament_matches (tournament_id, recorded_at);
create index tournament_matches_game_idx on public.tournament_matches (game);

-- Формула пішімі (бекітуге дейін өзгермейтін нұсқа): орын кестесі + қатысу ұпайы + ең аз гильдия саны
create or replace function public.a782_rating_config_valid(p jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(p) = 'object'
    and p->>'type' = 'placement_table'
    and jsonb_typeof(p->'places') = 'array'
    and jsonb_array_length(p->'places') between 1 and 64
    and not exists (select 1 from jsonb_array_elements(p->'places') v
                    where jsonb_typeof(v) <> 'number' or (v::text)::numeric <> floor((v::text)::numeric) or (v::text)::numeric not between 0 and 10000)
    and not exists (select 1 from jsonb_array_elements(p->'places') with ordinality a(v, i)
                    join jsonb_array_elements(p->'places') with ordinality b(v, i) on b.i = a.i + 1
                    where (b.v::text)::numeric > (a.v::text)::numeric)
    and jsonb_typeof(p->'participation') = 'number' and (p->>'participation')::numeric between 0 and 1000
    and (p->>'participation')::numeric = floor((p->>'participation')::numeric)
    and jsonb_typeof(p->'min_guilds') = 'number' and (p->>'min_guilds')::numeric between 2 and 256
    and (p->>'min_guilds')::numeric = floor((p->>'min_guilds')::numeric)
    and (not (p ? 'match_win') or (jsonb_typeof(p->'match_win') = 'number' and (p->>'match_win')::numeric between 0 and 1000
         and (p->>'match_win')::numeric = floor((p->>'match_win')::numeric)))
    and not exists (select 1 from jsonb_object_keys(p) k where k not in ('type', 'places', 'participation', 'min_guilds', 'match_win')), false)
$$;
alter table public.rating_formulas add constraint rating_formulas_config_valid check (public.a782_rating_config_valid(config));

-- ---------- 4. Гильдиядан шыққан ойыншы басталмаған турнир құрамынан алынады ----------
create or replace function public.a782_roster_member_left()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.left_at is not null and old.left_at is null then
    update public.tournament_roster r set removed_at = now()
      from public.tournaments t
     where r.tournament_id = t.id and t.status in ('draft', 'registration')
       and r.guild_id = new.guild_id and r.account_id = new.account_id and r.removed_at is null;
  end if;
  return new;
end;
$$;
create trigger guild_members_left_roster after update of left_at on public.guild_members
  for each row execute function public.a782_roster_member_left();

-- ---------- 5. Ойын слагын атауға айналдыру (тек белсенді ойын) ----------
create or replace function public.a782_game_name(p_slug text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare v text;
begin
  select name into v from public.games where slug = p_slug and status = 'active';
  if not found then raise exception 'Ойын табылмады' using errcode = 'P0002'; end if;
  return v;
end;
$$;

-- ---------- 6. Иесі: турнир құру / өзгерту ----------
create or replace function public.a782_admin_save_tournament(
  p_actor uuid, p_id uuid, p_slug text, p_title text, p_game_slug text, p_description text, p_rules text, p_prizes text,
  p_max_guilds integer, p_roster_min integer, p_roster_max integer, p_substitutes_max integer,
  p_registration_opens_at timestamptz, p_registration_closes_at timestamptz, p_starts_at timestamptz, p_ends_at timestamptz)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_game text := public.a782_game_name(p_game_slug);
  v_id uuid;
  v_status text;
  v_old_game text;
begin
  if p_starts_at is null then raise exception 'Басталу уақыты керек' using errcode = '22023'; end if;
  if p_id is null then
    insert into public.tournaments (slug, title, game, description, rules, prizes, max_guilds, roster_min, roster_max, substitutes_max,
                                    registration_opens_at, registration_closes_at, starts_at, ends_at, created_by)
    values (p_slug, btrim(p_title), v_game, coalesce(p_description, ''), coalesce(p_rules, ''), coalesce(p_prizes, ''), p_max_guilds,
            coalesce(p_roster_min, 1), coalesce(p_roster_max, 5), coalesce(p_substitutes_max, 2),
            p_registration_opens_at, p_registration_closes_at, p_starts_at, p_ends_at, p_actor)
    returning id into v_id;
  else
    select status, game into v_status, v_old_game from public.tournaments where id = p_id for update;
    if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
    if v_status not in ('draft', 'registration') then
      raise exception 'Басталған не аяқталған турнирді өзгертуге болмайды' using errcode = 'P0001';
    end if;
    if v_game <> v_old_game and exists (select 1 from public.tournament_registrations where tournament_id = p_id) then
      raise exception 'Тіркелген гильдиялар бар: ойынды өзгертуге болмайды' using errcode = 'P0001';
    end if;
    if p_max_guilds is not null and p_max_guilds < (select count(*) from public.tournament_registrations where tournament_id = p_id and status = 'approved') then
      raise exception 'Қабылданған гильдиялар саны жаңа шектен көп' using errcode = 'P0001';
    end if;
    if v_game <> v_old_game then
      -- Тек тіркелу жоқ кезде: ойын ауыстыру = жаңа турнир (триггер атауды ғана каскадпен өткізеді)
      raise exception 'Ойынды өзгерту үшін жаңа турнир құрыңыз' using errcode = 'P0001';
    end if;
    update public.tournaments set slug = p_slug, title = btrim(p_title), description = coalesce(p_description, ''), rules = coalesce(p_rules, ''),
           prizes = coalesce(p_prizes, ''), max_guilds = p_max_guilds, roster_min = coalesce(p_roster_min, 1), roster_max = coalesce(p_roster_max, 5),
           substitutes_max = coalesce(p_substitutes_max, 2), registration_opens_at = p_registration_opens_at,
           registration_closes_at = p_registration_closes_at, starts_at = p_starts_at, ends_at = p_ends_at, updated_at = now()
     where id = p_id;
    v_id := p_id;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', case when p_id is null then 'tournament.created' else 'tournament.updated' end, 'tournament', v_id::text,
          jsonb_build_object('game', v_game, 'slug', p_slug));
  return v_id;
end;
$$;

-- ---------- 7. Иесі: мәртебе (draft → registration → ongoing; кез келген аяқталмаған → cancelled) ----------
create or replace function public.a782_admin_set_tournament_status(p_actor uuid, p_id uuid, p_status text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_status text;
begin
  select status into v_status from public.tournaments where id = p_id for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if not ((v_status = 'draft' and p_status = 'registration')
       or (v_status = 'registration' and p_status in ('draft', 'ongoing'))
       or (v_status in ('draft', 'registration', 'ongoing') and p_status = 'cancelled')) then
    raise exception 'Мәртебені % → % өзгертуге болмайды (аяқтау тек нәтиже енгізу арқылы)', v_status, coalesce(p_status, '∅') using errcode = 'P0001';
  end if;
  if p_status = 'ongoing' then
    if (select count(*) from public.tournament_registrations r join public.guilds g on g.id = r.guild_id
         where r.tournament_id = p_id and r.status = 'approved' and g.status = 'active') < 2 then
      raise exception 'Бастау үшін кемінде 2 қабылданған гильдия керек' using errcode = 'P0001';
    end if;
    update public.tournament_registrations set status = 'rejected', decided_at = now(), decided_by = p_actor
     where tournament_id = p_id and status = 'pending';
  end if;
  update public.tournaments set status = p_status, updated_at = now() where id = p_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.status', 'tournament', p_id::text, jsonb_build_object('from', v_status, 'to', p_status));
end;
$$;

-- ---------- 8. Басшы: гильдияны турнирге тіркеу / тіркеуді қайтарып алу ----------
create or replace function public.a782_register_guild(p_actor uuid, p_actor_kind text, p_tournament uuid, p_guild uuid)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_game text;
  v_id uuid;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit'); -- гильдия құлыпталады (бірінші)
  select g.game into v_game from public.guilds g where g.id = p_guild and g.status = 'active';
  if not found then raise exception 'Тек белсенді гильдия тіркеле алады' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.guild_alliance_memberships a where a.guild_id = p_guild and a.left_at is null) then
    raise exception 'Гильдия A782 одағында емес' using errcode = 'P0001';
  end if;
  select * into t from public.tournaments where id = p_tournament for share;
  if not found or t.status = 'draft' then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.game <> v_game then
    raise exception 'Гильдия мен турнирдің ойыны әртүрлі' using errcode = '23514';
  end if;
  if t.status <> 'registration'
     or (t.registration_opens_at is not null and now() < t.registration_opens_at)
     or (t.registration_closes_at is not null and now() >= t.registration_closes_at) then
    raise exception 'Тіркеу ашық емес' using errcode = 'P0001';
  end if;
  insert into public.tournament_registrations (tournament_id, guild_id, game, registered_by)
  values (p_tournament, p_guild, v_game, coalesce(p_actor, (select m.account_id from public.guild_members m where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null)))
  returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'tournament.registered', 'tournament', p_tournament::text, jsonb_build_object('guild', p_guild, 'registration', v_id));
  return v_id;
end;
$$;

create or replace function public.a782_withdraw_registration(p_actor uuid, p_actor_kind text, p_registration uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_guild uuid;
  v_tournament uuid;
begin
  select guild_id into v_guild from public.tournament_registrations where id = p_registration;
  if not found then raise exception 'Тіркеу табылмады' using errcode = 'P0002'; end if;
  perform public.a782_require_manager(v_guild, p_actor, p_actor_kind, 'reduce');
  perform 1 from public.tournaments t join public.tournament_registrations r on r.tournament_id = t.id where r.id = p_registration for update of t;
  select r.tournament_id into v_tournament from public.tournament_registrations r join public.tournaments t on t.id = r.tournament_id
   where r.id = p_registration and r.status in ('pending', 'approved') and t.status = 'registration' for update of r;
  if not found then raise exception 'Тіркеуді қазір қайтарып алуға болмайды' using errcode = 'P0001'; end if;
  update public.tournament_registrations set status = 'withdrawn', decided_at = now(), decided_by = p_actor where id = p_registration;
  update public.tournament_roster set removed_at = now() where registration_id = p_registration and removed_at is null;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'tournament.withdrawn', 'tournament', v_tournament::text, jsonb_build_object('registration', p_registration));
end;
$$;

-- ---------- 9. Басшы: турнир құрамы (негізгі + қосалқы). Тек осы гильдияның белсенді мүшелері ----------
create or replace function public.a782_set_roster(p_actor uuid, p_actor_kind text, p_registration uuid, p_main uuid[], p_subs uuid[])
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
  t record;
  v_all uuid[];
  v_main int := coalesce(cardinality(p_main), 0);
  v_subs int := coalesce(cardinality(p_subs), 0);
  v_ok int;
begin
  select guild_id into r from public.tournament_registrations where id = p_registration;
  if not found then raise exception 'Тіркеу табылмады' using errcode = 'P0002'; end if;
  perform public.a782_require_manager(r.guild_id, p_actor, p_actor_kind, 'edit');
  select * into t from public.tournaments where id = (select tournament_id from public.tournament_registrations where id = p_registration) for update;
  select * into r from public.tournament_registrations where id = p_registration for update;
  if r.status not in ('pending', 'approved') or t.status <> 'registration' then
    raise exception 'Құрамды тек тіркеу кезінде өзгертуге болады' using errcode = 'P0001';
  end if;
  if v_main < t.roster_min or v_main > t.roster_max or v_subs > t.substitutes_max then
    raise exception 'Құрам: негізгі % – %, қосалқы ең көбі %', t.roster_min, t.roster_max, t.substitutes_max using errcode = '22023';
  end if;
  v_all := coalesce(p_main, '{}') || coalesce(p_subs, '{}');
  if array_position(v_all, null) is not null or (select count(distinct x) from unnest(v_all) x) <> cardinality(v_all) then
    raise exception 'Құрамда бос не қайталанған ойыншы бар' using errcode = '22023';
  end if;
  -- Аккаунттар UUID ретімен құлыпталады; әрқайсысы осы гильдияның (демек осы ойынның) белсенді мүшесі, бұғатталмаған
  select count(*) into v_ok from (
    select a.id from public.accounts a
     where a.id = any (v_all) and a.status = 'active'
       and exists (select 1 from public.guild_members m where m.guild_id = r.guild_id and m.account_id = a.id and m.left_at is null and m.game = t.game)
     order by a.id for share of a) x;
  if v_ok <> cardinality(v_all) then
    raise exception 'Құрамда гильдияның белсенді мүшесі емес не бұғатталған ойыншы бар' using errcode = '23514';
  end if;
  update public.tournament_roster set removed_at = now() where registration_id = p_registration and removed_at is null;
  insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id, slot, added_by)
  select p_registration, r.tournament_id, r.guild_id, x, 'main', p_actor from unnest(coalesce(p_main, '{}')) x
  union all
  select p_registration, r.tournament_id, r.guild_id, x, 'substitute', p_actor from unnest(coalesce(p_subs, '{}')) x;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'tournament.roster', 'tournament', r.tournament_id::text,
          jsonb_build_object('registration', p_registration, 'main', v_main, 'subs', v_subs));
end;
$$;

-- ---------- 10. Иесі: тіркеуді қабылдау / қабылдамау (орын саны турнир құлпымен тексеріледі; құрам міндетті емес — ойыншы саны ережеде) ----------
create or replace function public.a782_admin_decide_registration(p_actor uuid, p_registration uuid, p_approve boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
  t record;
begin
  if p_approve is null then raise exception 'Шешім керек' using errcode = '22023'; end if;
  select tournament_id into r from public.tournament_registrations where id = p_registration;
  if not found then raise exception 'Тіркеу табылмады' using errcode = 'P0002'; end if;
  select * into t from public.tournaments where id = r.tournament_id for update;
  select * into r from public.tournament_registrations where id = p_registration for update;
  if r.status <> 'pending' or t.status <> 'registration' then
    raise exception 'Бұл тіркеу шешім күтпейді' using errcode = 'P0001';
  end if;
  if p_approve then
    if not exists (select 1 from public.guilds g where g.id = r.guild_id and g.status = 'active')
       or not exists (select 1 from public.guild_alliance_memberships a where a.guild_id = r.guild_id and a.left_at is null) then
      raise exception 'Гильдия белсенді емес не одақта емес' using errcode = 'P0001';
    end if;
    if t.max_guilds is not null and (select count(*) from public.tournament_registrations where tournament_id = t.id and status = 'approved') >= t.max_guilds then
      raise exception 'Орын қалмады' using errcode = 'P0001';
    end if;
  end if;
  update public.tournament_registrations set status = case when p_approve then 'approved' else 'rejected' end,
         decided_at = now(), decided_by = p_actor where id = p_registration;
  if not p_approve then
    update public.tournament_roster set removed_at = now() where registration_id = p_registration and removed_at is null;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', case when p_approve then 'tournament.registration_approved' else 'tournament.registration_rejected' end,
          'tournament', t.id::text, jsonb_build_object('registration', p_registration, 'guild', r.guild_id));
end;
$$;

-- ---------- 10а. Иесі: гильдияны тізімнен тікелей қосу (бірден қабылданған; құрам міндетті емес) ----------
create or replace function public.a782_admin_add_guild(p_actor uuid, p_tournament uuid, p_guild uuid)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_game text;
  v_leader uuid;
  v_id uuid;
begin
  select g.game into v_game from public.guilds g where g.id = p_guild and g.status = 'active';
  if not found then raise exception 'Тек белсенді гильдия қосылады' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.guild_alliance_memberships a where a.guild_id = p_guild and a.left_at is null) then
    raise exception 'Гильдия A782 одағында емес' using errcode = 'P0001';
  end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.game <> v_game then raise exception 'Гильдия мен турнирдің ойыны әртүрлі' using errcode = '23514'; end if;
  if t.status not in ('draft', 'registration') then raise exception 'Гильдияны тек басталмаған турнирге қосуға болады' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_registrations where tournament_id = t.id and guild_id = p_guild and status in ('pending', 'approved')) then
    raise exception 'Гильдия бұл турнирде бұрыннан бар (өтінімді қабылдаңыз)' using errcode = '23505';
  end if;
  if t.max_guilds is not null and (select count(*) from public.tournament_registrations where tournament_id = t.id and status = 'approved') >= t.max_guilds then
    raise exception 'Орын қалмады' using errcode = 'P0001';
  end if;
  select m.account_id into v_leader from public.guild_members m where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null;
  if v_leader is null then raise exception 'Гильдияның басшысы жоқ' using errcode = 'P0001'; end if;
  insert into public.tournament_registrations (tournament_id, guild_id, game, registered_by, status, decided_at, decided_by)
  values (p_tournament, p_guild, v_game, coalesce(p_actor, v_leader), 'approved', now(), p_actor)
  returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.guild_added', 'tournament', p_tournament::text, jsonb_build_object('guild', p_guild, 'registration', v_id));
  return v_id;
end;
$$;

-- ---------- 10б. Иесі: матч нәтижесі (гильдияға есептеледі; тек осы турнирге қабылданған, осы ойынның гильдиялары) ----------
create or replace function public.a782_admin_record_match(p_actor uuid, p_tournament uuid, p_guild_a uuid, p_guild_b uuid, p_score_a integer, p_score_b integer, p_round text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_id uuid;
begin
  if p_guild_a is null or p_guild_b is null or p_guild_a = p_guild_b then raise exception 'Екі түрлі гильдия керек' using errcode = '22023'; end if;
  if p_score_a is null or p_score_b is null or p_score_a not between 0 and 999 or p_score_b not between 0 and 999 then
    raise exception 'Есеп 0–999' using errcode = '22023';
  end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Матч тек жүріп жатқан турнирге енгізіледі' using errcode = 'P0001'; end if;
  if (select count(*) from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved' and r.guild_id in (p_guild_a, p_guild_b)) <> 2 then
    raise exception 'Екі гильдия да осы турнирге қабылданған болуы керек' using errcode = '23514';
  end if;
  insert into public.tournament_matches (tournament_id, game, guild_a, guild_b, score_a, score_b, round, recorded_by)
  values (p_tournament, t.game, p_guild_a, p_guild_b, p_score_a, p_score_b, left(btrim(coalesce(p_round, '')), 60), p_actor)
  returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.match', 'tournament', p_tournament::text,
          jsonb_build_object('match', v_id, 'a', p_guild_a, 'b', p_guild_b, 'score', p_score_a || ':' || p_score_b));
  return v_id;
end;
$$;

create or replace function public.a782_admin_delete_match(p_actor uuid, p_match uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_t uuid;
begin
  select tournament_id into v_t from public.tournament_matches where id = p_match;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  perform 1 from public.tournaments where id = v_t and status = 'ongoing' for update;
  if not found then raise exception 'Аяқталған турнирдің матчын өзгертуге болмайды' using errcode = 'P0001'; end if;
  delete from public.tournament_matches where id = p_match;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.match_deleted', 'tournament', v_t::text, jsonb_build_object('match', p_match));
end;
$$;

-- Гильдияның матч статистикасы (тек бір ойын ішінде): жеңіс / тең / жеңіліс
create or replace function public.a782_guild_match_stats(p_game text)
returns table (guild_id uuid, matches bigint, wins bigint, draws bigint, losses bigint)
language sql
stable
set search_path = ''
as $$
  select x.g, count(*), count(*) filter (where x.my > x.op), count(*) filter (where x.my = x.op), count(*) filter (where x.my < x.op)
    from (select guild_a as g, score_a as my, score_b as op from public.tournament_matches where game = p_game
          union all
          select guild_b, score_b, score_a from public.tournament_matches where game = p_game) x
   group by x.g
$$;

-- ---------- 11. Иесі: нәтиже енгізу → турнир аяқталады. Ұпай БЕРІЛМЕЙДІ (формула бөлек бекітіледі) ----------
create or replace function public.a782_admin_record_results(p_actor uuid, p_tournament uuid, p_results jsonb)
returns void
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_n int;
begin
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Нәтиже тек жүріп жатқан турнирге енгізіледі' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_results) <> 'array' or jsonb_array_length(p_results) < 1 or jsonb_array_length(p_results) > 256 then
    raise exception 'Нәтиже тізімі керек' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_results) e
              where jsonb_typeof(e) <> 'object' or jsonb_typeof(e->'place') <> 'number' or jsonb_typeof(e->'guild_id') <> 'string'
                 or (e->>'guild_id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                 or (e->>'place')::numeric <> floor((e->>'place')::numeric) or (e->>'place')::numeric not between 1 and 256) then
    raise exception 'Нәтиже пішімі дұрыс емес' using errcode = '22023';
  end if;
  select count(*) into v_n from jsonb_array_elements(p_results);
  if (select count(distinct e->>'guild_id') from jsonb_array_elements(p_results) e) <> v_n
     or (select count(distinct (e->>'place')::int) from jsonb_array_elements(p_results) e) <> v_n then
    raise exception 'Гильдия не орын қайталанады' using errcode = '22023';
  end if;
  -- Әр гильдия осы турнирге қабылданған болуы керек (демек осы ойынның гильдиясы)
  if exists (select 1 from jsonb_array_elements(p_results) e
              where not exists (select 1 from public.tournament_registrations r
                                 where r.tournament_id = p_tournament and r.guild_id = (e->>'guild_id')::uuid and r.status = 'approved')) then
    raise exception 'Нәтижеде турнирге қабылданбаған гильдия бар' using errcode = '23514';
  end if;
  insert into public.tournament_results (tournament_id, guild_id, game, place, recorded_by)
  select p_tournament, (e->>'guild_id')::uuid, t.game, (e->>'place')::int, p_actor from jsonb_array_elements(p_results) e;
  update public.tournaments set status = 'finished', ends_at = coalesce(ends_at, greatest(now(), starts_at)), updated_at = now() where id = p_tournament;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.results', 'tournament', p_tournament::text, jsonb_build_object('count', v_n));
end;
$$;

-- ---------- 12. Иесі: рейтинг формуласы (нұсқа сақтау және бекіту — тек иесінің нақты шешімімен) ----------
create or replace function public.a782_admin_save_rating_formula(p_actor uuid, p_game_slug text, p_config jsonb, p_note text)
returns bigint
language plpgsql
set search_path = ''
as $$
declare
  v_game text := public.a782_game_name(p_game_slug);
  v_id bigint;
begin
  perform 1 from public.games where name = v_game for update; -- нұсқа нөмірі қатар сұраныста қайталанбайды
  insert into public.rating_formulas (game, version, config, note)
  values (v_game, coalesce((select max(version) from public.rating_formulas where game = v_game), 0) + 1, p_config, coalesce(btrim(p_note), ''))
  returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'rating.formula_saved', 'rating_formula', v_id::text, jsonb_build_object('game', v_game));
  return v_id;
end;
$$;

create or replace function public.a782_admin_approve_rating_formula(p_actor uuid, p_formula bigint)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f record;
begin
  select * into f from public.rating_formulas where id = p_formula;
  if not found then raise exception 'Формула табылмады' using errcode = 'P0002'; end if;
  perform 1 from public.games where name = f.game for update;
  select * into f from public.rating_formulas where id = p_formula for update;
  if f.status <> 'draft' then raise exception 'Тек жоба нұсқасы бекітіледі' using errcode = 'P0001'; end if;
  update public.rating_formulas set status = 'retired' where game = f.game and status = 'approved';
  update public.rating_formulas set status = 'approved', approved_at = now() where id = p_formula;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'rating.formula_approved', 'rating_formula', p_formula::text, jsonb_build_object('game', f.game, 'version', f.version));
end;
$$;

-- ---------- 13. Иесі: аяқталған турнирдің ұпайын бекітілген формуламен беру (бір рет; тек сол ойынның рейтингіне) ----------
create or replace function public.a782_admin_award_tournament_rating(p_actor uuid, p_tournament uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  f record;
  v_places jsonb;
  v_n int := 0;
  v_k int;
begin
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'finished' then raise exception 'Ұпай тек аяқталған турнирге беріледі' using errcode = 'P0001'; end if;
  select * into f from public.rating_formulas where game = t.game and status = 'approved';
  if not found then raise exception 'Бұл ойынның рейтинг формуласы әлі бекітілмеген' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_awards where tournament_id = p_tournament)
     or exists (select 1 from public.rating_events where tournament_id = p_tournament) then
    raise exception 'Бұл турнирдің ұпайы бұрын берілген' using errcode = 'P0001';
  end if;
  if (select count(*) from public.tournament_registrations where tournament_id = p_tournament and status = 'approved') < (f.config->>'min_guilds')::int then
    raise exception 'Қатысушы гильдиялар саны формуладағы ең аз саннан аз' using errcode = 'P0001';
  end if;
  v_places := f.config->'places';
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
  select r.guild_id, t.game, 'tournament_place', (v_places->>(r.place - 1))::int, p_tournament, f.id,
         'Турнир: ' || left(t.title, 200) || ' — ' || r.place || '-орын (формула v' || f.version || ')', p_actor
    from public.tournament_results r
   where r.tournament_id = p_tournament and r.place <= jsonb_array_length(v_places) and (v_places->>(r.place - 1))::int > 0;
  get diagnostics v_k = row_count; v_n := v_n + v_k;
  if (f.config->>'participation')::int > 0 then
    insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
    select r.guild_id, t.game, 'participation', (f.config->>'participation')::int, p_tournament, f.id,
           'Турнирге қатысу: ' || left(t.title, 200) || ' (формула v' || f.version || ')', p_actor
      from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved';
    get diagnostics v_k = row_count; v_n := v_n + v_k;
  end if;
  if coalesce((f.config->>'match_win')::int, 0) > 0 then
    insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
    select w.g, t.game, 'verified_activity', w.n * (f.config->>'match_win')::int, p_tournament, f.id,
           'Матч жеңістері: ' || w.n || ' — ' || left(t.title, 200) || ' (формула v' || f.version || ')', p_actor
      from (select case when score_a > score_b then guild_a else guild_b end as g, count(*) as n
              from public.tournament_matches where tournament_id = p_tournament and score_a <> score_b group by 1) w;
    get diagnostics v_k = row_count; v_n := v_n + v_k;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'rating.awarded', 'tournament', p_tournament::text, jsonb_build_object('events', v_n, 'formula', f.id));
  insert into public.tournament_awards (tournament_id, game, formula_id, events, awarded_by) values (p_tournament, t.game, f.id, v_n, p_actor);
  return v_n;
end;
$$;

-- ---------- 14. Оқу: ойындар тізімі (әдепкі — ең кіші sort_order) ----------
create or replace function public.a782_game_list()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'slug', x.slug, 'name', x.name, 'sort_order', x.sort_order,
           'guilds', (select count(*) from public.guilds g where g.game = x.name and g.status in ('active', 'suspended')
                        and exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null)),
           'tournaments', (select count(*) from public.tournaments t where t.game = x.name and t.status <> 'draft'),
           'formula_version', (select f.version from public.rating_formulas f where f.game = x.name and f.status = 'approved')
         ) order by x.sort_order, x.name), '[]'::jsonb)
  from public.games x where x.status = 'active'
$$;

-- ---------- 15. Оқу: бір ойынның гильдиялары (ұпай тек осы ойынның оқиғаларынан) ----------
create or replace function public.a782_game_guilds(p_game_slug text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_game text := public.a782_game_name(p_game_slug);
begin
  return jsonb_build_object('game', jsonb_build_object('slug', p_game_slug, 'name', v_game), 'guilds', (
    select coalesce(jsonb_agg(to_jsonb(x) order by x.points desc, x.name), '[]'::jsonb) from (
      select g.id, g.slug, g.name, g.game, g.logo_url, g.banner_url, g.accent_color, g.status,
             (select count(*) from public.guild_members m where m.guild_id = g.id and m.left_at is null) as member_count,
             (select coalesce(sum(e.points), 0) from public.rating_events e where e.guild_id = g.id and e.game = v_game) as points,
             coalesce(st.wins, 0) as wins, coalesce(st.draws, 0) as draws, coalesce(st.losses, 0) as losses
        from public.guilds g left join public.a782_guild_match_stats(v_game) st on st.guild_id = g.id
       where g.game = v_game and g.status in ('active', 'suspended')
         and exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null)) x));
end;
$$;

-- ---------- 16. Оқу: бір ойынның тәуелсіз рейтингі (орын өзгерісі — 7 күн бұрынғы орынмен салыстыру) ----------
create or replace function public.a782_game_rating(p_game_slug text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_game text := public.a782_game_name(p_game_slug);
begin
  return jsonb_build_object(
    'game', jsonb_build_object('slug', p_game_slug, 'name', v_game),
    'formula_version', (select f.version from public.rating_formulas f where f.game = v_game and f.status = 'approved'),
    'entries', (
      with eligible as (
        select g.id, g.slug, g.name, g.logo_url, g.banner_url, g.accent_color from public.guilds g
         where g.game = v_game and g.status = 'active'
           and exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null)
      ), now_pts as (
        select e.guild_id, sum(e.points) as points, count(distinct e.tournament_id) as tournaments, max(e.created_at) as last_at
          from public.rating_events e join eligible g on g.id = e.guild_id
         where e.game = v_game group by e.guild_id
      ), prev_pts as (
        select e.guild_id, sum(e.points) as points from public.rating_events e join eligible g on g.id = e.guild_id
         where e.game = v_game and e.created_at <= now() - interval '7 days' group by e.guild_id
      ), st as (
        select * from public.a782_guild_match_stats(v_game)
      ), ranked as (
        select n.*, rank() over (order by n.points desc) as rnk from now_pts n where n.points <> 0
      ), prev_ranked as (
        select p.guild_id, rank() over (order by p.points desc) as rnk from prev_pts p where p.points <> 0
      )
      select coalesce(jsonb_agg(jsonb_build_object(
               'rank', r.rnk, 'prev_rank', pr.rnk, 'change', pr.rnk - r.rnk,
               'id', g.id, 'slug', g.slug, 'name', g.name, 'logo_url', g.logo_url, 'accent_color', g.accent_color,
               'banner_url', case when r.rnk <= 3 then g.banner_url end,
               'points', r.points, 'tournaments', r.tournaments,
               'wins', coalesce(st.wins, 0), 'draws', coalesce(st.draws, 0), 'losses', coalesce(st.losses, 0)
             ) order by r.rnk, g.name), '[]'::jsonb)
        from ranked r join eligible g on g.id = r.guild_id left join prev_ranked pr on pr.guild_id = r.guild_id
        left join st on st.guild_id = r.guild_id));
end;
$$;

-- ---------- 17. Оқу: бір ойынның турнирлері (жобалар көрсетілмейді) ----------
create or replace function public.a782_tournament_list(p_game_slug text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_game text := public.a782_game_name(p_game_slug);
begin
  return (select coalesce(jsonb_agg(jsonb_build_object(
            'id', t.id, 'slug', t.slug, 'title', t.title, 'game', t.game, 'status', t.status, 'starts_at', t.starts_at, 'ends_at', t.ends_at,
            'registration_opens_at', t.registration_opens_at, 'registration_closes_at', t.registration_closes_at,
            'max_guilds', t.max_guilds, 'prizes', t.prizes,
            'approved', (select count(*) from public.tournament_registrations r where r.tournament_id = t.id and r.status = 'approved'))
          order by case t.status when 'ongoing' then 0 when 'registration' then 1 when 'finished' then 2 else 3 end, t.starts_at desc), '[]'::jsonb)
    from public.tournaments t where t.game = v_game and t.status <> 'draft');
end;
$$;

-- ---------- 18. Оқу: турнир беті (Telegram ID жоқ). Көрушi осы ойынның гильдия басшысы болса — өз тіркеуі мен құрамы ----------
create or replace function public.a782_tournament_detail(p_slug text, p_viewer uuid default null)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  t record;
  v_my jsonb;
  v_guild uuid;
begin
  select * into t from public.tournaments where slug = p_slug and status <> 'draft';
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if p_viewer is not null then
    select m.guild_id into v_guild from public.guild_members m join public.guilds g on g.id = m.guild_id
     where m.account_id = p_viewer and m.role = 'leader' and m.left_at is null and m.game = t.game and g.status = 'active';
    if v_guild is not null then
      v_my := jsonb_build_object(
        'guild', (select jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name) from public.guilds g where g.id = v_guild),
        'registration', (select jsonb_build_object('id', r.id, 'status', r.status) from public.tournament_registrations r
                          where r.tournament_id = t.id and r.guild_id = v_guild and r.status in ('pending', 'approved')),
        'roster', (select coalesce(jsonb_agg(jsonb_build_object('account_id', a.id, 'display_name', a.display_name, 'slot', tr.slot) order by tr.slot, a.display_name), '[]'::jsonb)
                     from public.tournament_roster tr join public.tournament_registrations r on r.id = tr.registration_id
                     join public.accounts a on a.id = tr.account_id
                    where r.tournament_id = t.id and r.guild_id = v_guild and r.status in ('pending', 'approved') and tr.removed_at is null),
        'members', (select coalesce(jsonb_agg(jsonb_build_object('account_id', a.id, 'display_name', a.display_name) order by a.display_name), '[]'::jsonb)
                      from public.guild_members m join public.accounts a on a.id = m.account_id
                     where m.guild_id = v_guild and m.left_at is null and a.status = 'active'));
    end if;
  end if;
  return jsonb_build_object(
    'id', t.id, 'slug', t.slug, 'title', t.title, 'game', t.game,
    'game_slug', (select slug from public.games where name = t.game),
    'description', t.description, 'rules', t.rules, 'prizes', t.prizes, 'status', t.status,
    'starts_at', t.starts_at, 'ends_at', t.ends_at, 'registration_opens_at', t.registration_opens_at, 'registration_closes_at', t.registration_closes_at,
    'max_guilds', t.max_guilds, 'roster_min', t.roster_min, 'roster_max', t.roster_max, 'substitutes_max', t.substitutes_max,
    'guilds', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name, 'logo_url', g.logo_url, 'accent_color', g.accent_color) order by g.name), '[]'::jsonb)
                 from public.tournament_registrations r join public.guilds g on g.id = r.guild_id
                where r.tournament_id = t.id and r.status = 'approved'),
    'results', (select coalesce(jsonb_agg(jsonb_build_object('place', r.place, 'id', g.id, 'slug', g.slug, 'name', g.name, 'logo_url', g.logo_url) order by r.place), '[]'::jsonb)
                  from public.tournament_results r join public.guilds g on g.id = r.guild_id where r.tournament_id = t.id),
    'rating_awarded', exists (select 1 from public.tournament_awards a where a.tournament_id = t.id),
    'matches', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'round', m.round, 'score_a', m.score_a, 'score_b', m.score_b,
                   'a', jsonb_build_object('slug', ga.slug, 'name', ga.name), 'b', jsonb_build_object('slug', gb.slug, 'name', gb.name)) order by m.recorded_at), '[]'::jsonb)
                  from public.tournament_matches m join public.guilds ga on ga.id = m.guild_a join public.guilds gb on gb.id = m.guild_b where m.tournament_id = t.id),
    'standings', (select coalesce(jsonb_agg(jsonb_build_object('slug', g.slug, 'name', g.name, 'wins', s.w, 'draws', s.d, 'losses', s.l) order by s.w desc, s.d desc, s.l, g.name), '[]'::jsonb)
                    from (select x.g, count(*) filter (where x.my > x.op) w, count(*) filter (where x.my = x.op) d, count(*) filter (where x.my < x.op) l
                            from (select guild_a g, score_a my, score_b op from public.tournament_matches where tournament_id = t.id
                                  union all select guild_b, score_b, score_a from public.tournament_matches where tournament_id = t.id) x group by x.g) s
                    join public.guilds g on g.id = s.g),
    'my', v_my);
end;
$$;

-- ---------- 19. Оқу: иесінің турнир панелі (барлық мәртебе, тіркеулер мен құрамдар) ----------
create or replace function public.a782_admin_tournaments(p_game_slug text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_game text := public.a782_game_name(p_game_slug);
begin
  return jsonb_build_object(
    'tournaments', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', t.id, 'slug', t.slug, 'title', t.title, 'status', t.status, 'starts_at', t.starts_at, 'ends_at', t.ends_at,
        'registration_opens_at', t.registration_opens_at, 'registration_closes_at', t.registration_closes_at,
        'max_guilds', t.max_guilds, 'roster_min', t.roster_min, 'roster_max', t.roster_max, 'substitutes_max', t.substitutes_max,
        'description', t.description, 'rules', t.rules, 'prizes', t.prizes,
        'rating_awarded', exists (select 1 from public.tournament_awards a where a.tournament_id = t.id),
        'registrations', (select coalesce(jsonb_agg(jsonb_build_object(
              'id', r.id, 'status', r.status, 'guild', jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name),
              'main', (select count(*) from public.tournament_roster tr where tr.registration_id = r.id and tr.removed_at is null and tr.slot = 'main'),
              'subs', (select count(*) from public.tournament_roster tr where tr.registration_id = r.id and tr.removed_at is null and tr.slot = 'substitute'),
              'place', (select x.place from public.tournament_results x where x.tournament_id = t.id and x.guild_id = g.id))
            order by r.created_at), '[]'::jsonb)
          from public.tournament_registrations r join public.guilds g on g.id = r.guild_id where r.tournament_id = t.id),
        'matches', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'round', m.round, 'score_a', m.score_a, 'score_b', m.score_b,
                       'a', ga.name, 'b', gb.name) order by m.recorded_at), '[]'::jsonb)
                      from public.tournament_matches m join public.guilds ga on ga.id = m.guild_a join public.guilds gb on gb.id = m.guild_b where m.tournament_id = t.id))
      order by t.starts_at desc), '[]'::jsonb) from public.tournaments t where t.game = v_game),
    'guilds', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) order by g.name), '[]'::jsonb)
                 from public.guilds g where g.game = v_game and g.status = 'active'
                  and exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null)),
    'formulas', (select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'version', f.version, 'status', f.status, 'config', f.config,
                    'note', f.note, 'created_at', f.created_at, 'approved_at', f.approved_at) order by f.version desc), '[]'::jsonb)
                   from public.rating_formulas f where f.game = v_game));
end;
$$;

-- ---------- Қауіпсіздік ----------
alter table public.rating_formulas enable row level security;
revoke all on table public.rating_formulas from anon, authenticated, service_role;
grant select, insert, update on table public.rating_formulas to service_role;
alter table public.tournament_awards enable row level security;
revoke all on table public.tournament_awards from anon, authenticated, service_role;
grant select, insert on table public.tournament_awards to service_role; -- ұпай беру функциясы жазады
alter table public.tournament_matches enable row level security;
revoke all on table public.tournament_matches from anon, authenticated, service_role;
grant select, insert, delete on table public.tournament_matches to service_role;

do $$
declare f text;
begin
  foreach f in array array[
    'public.a782_game_immutable()',
    'public.a782_rating_config_valid(jsonb)',
    'public.a782_roster_member_left()',
    'public.a782_game_name(text)',
    'public.a782_admin_save_tournament(uuid, uuid, text, text, text, text, text, text, integer, integer, integer, integer, timestamptz, timestamptz, timestamptz, timestamptz)',
    'public.a782_admin_set_tournament_status(uuid, uuid, text)',
    'public.a782_register_guild(uuid, text, uuid, uuid)',
    'public.a782_withdraw_registration(uuid, text, uuid)',
    'public.a782_set_roster(uuid, text, uuid, uuid[], uuid[])',
    'public.a782_admin_decide_registration(uuid, uuid, boolean)',
    'public.a782_admin_add_guild(uuid, uuid, uuid)',
    'public.a782_admin_record_match(uuid, uuid, uuid, uuid, integer, integer, text)',
    'public.a782_admin_delete_match(uuid, uuid)',
    'public.a782_guild_match_stats(text)',
    'public.a782_admin_record_results(uuid, uuid, jsonb)',
    'public.a782_admin_save_rating_formula(uuid, text, jsonb, text)',
    'public.a782_admin_approve_rating_formula(uuid, bigint)',
    'public.a782_admin_award_tournament_rating(uuid, uuid)',
    'public.a782_game_list()',
    'public.a782_game_guilds(text)',
    'public.a782_game_rating(text)',
    'public.a782_tournament_list(text)',
    'public.a782_tournament_detail(text, uuid)',
    'public.a782_admin_tournaments(text)'
  ] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;

commit;
