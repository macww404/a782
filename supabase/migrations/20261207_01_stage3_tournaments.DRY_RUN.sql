-- =====================================================================
-- A782 DIGITAL — 3-кезең: СЫНАУ НҰСҚАСЫ (тесттер + ROLLBACK: ештеңе сақталмайды) — турнирлер және ойын бойынша тәуелсіз рейтинг (SQL)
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

-- =====================================================================
-- A782 — 3-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Тест Telegram ID-лері: 999999990000101…112. Басында базада жоқ екені тексеріледі.
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;
insert into public.a782_settings (key, value) values ('storage_origin', 'https://abcdefghijklmnopqrst.supabase.co') on conflict (key) do update set value = excluded.value;

-- Орындалуы керек әрекет
create function pg_temp.ok(p_name text, p_sql text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok) values (p_name, true);
end $f$;

-- Тоқтатылуы керек әрекет (күтілген қате коды)
create function pg_temp.fails(p_name text, p_sql text, p_state text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, sqlstate = p_state,
      case when sqlstate = p_state then null else 'күтілген ' || p_state || ', келді ' || sqlstate || ' ' || sqlerrm end);
    return;
  end;
  insert into t_results (name, ok, detail) values (p_name, false, 'тоқтатылмады — шектеу жұмыс істемеді');
end $f$;

-- Шарт ақиқат болуы керек
create function pg_temp.is_true(p_name text, p_condition text) returns void language plpgsql as $f$
declare v boolean;
begin
  execute 'select (' || p_condition || ')' into v;
  insert into t_results (name, ok, detail) values (p_name, coalesce(v, false), case when coalesce(v, false) then null else 'шарт орындалмады' end);
end $f$;

-- Рұқсатсыз рөл бұл әрекетті орындай алмауы керек
create function pg_temp.denied(p_name text, p_role text, p_sql text) returns void language plpgsql as $f$
declare v_ok boolean; v_detail text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    execute p_sql;
    raise exception using errcode = 'A7820', message = 'рұқсатсыз орындалды';
  exception
    when insufficient_privilege then v_ok := true;
    when sqlstate 'A7820' then v_ok := false; v_detail := sqlerrm;
    when sqlstate 'A7821' then v_ok := false; v_detail := sqlerrm;
    when others then v_ok := false; v_detail := sqlstate || ' ' || sqlerrm;
  end;
  insert into t_results (name, ok, detail) values (p_name, v_ok, v_detail);
end $f$;

-- Транзакция соңындағы (commit) тексерістерді дәл қазір іске қосу
create function pg_temp.ok_now(p_name text, p_sql text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
    set constraints all immediate;
    set constraints all deferred;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok) values (p_name, true);
end $f$;

create function pg_temp.fails_now(p_name text, p_sql text, p_state text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
    set constraints all immediate;
  exception when others then
    set constraints all deferred;
    insert into t_results (name, ok, detail) values (p_name, sqlstate = p_state,
      case when sqlstate = p_state then null else 'күтілген ' || p_state || ', келді ' || sqlstate || ' ' || sqlerrm end);
    return;
  end;
  set constraints all deferred;
  insert into t_results (name, ok, detail) values (p_name, false, 'тоқтатылмады — шектеу жұмыс істемеді');
end $f$;

-- Рұқсаты бар рөл әрекетті орындай алуы керек (нәтиже кері қайтарылады)
create function pg_temp.as_role(p_name text, p_role text, p_sql text) returns void language plpgsql as $f$
declare v_ok boolean; v_detail text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    execute p_sql;
    raise exception using errcode = 'A7822', message = 'ok';
  exception
    when sqlstate 'A7822' then v_ok := true;
    when others then v_ok := false; v_detail := sqlstate || ' ' || sqlerrm;
  end;
  insert into t_results (name, ok, detail) values (p_name, v_ok, v_detail);
end $f$;

-- Бір рөлдің атынан бірнеше қадам + commit сәтіндегі тексерістер; күтілген нәтиже: ok немесе қате коды
create function pg_temp.as_role_steps(p_name text, p_role text, p_steps text[], p_expect text default 'ok') returns void language plpgsql as $f$
declare v_state text; v_msg text; q text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    foreach q in array p_steps loop execute q; end loop;
    set constraints all immediate;
    raise exception using errcode = 'A7822', message = 'ok';
  exception when others then
    v_state := sqlstate; v_msg := sqlerrm;
  end;
  set constraints all deferred;
  insert into t_results (name, ok, detail) values (p_name,
    (p_expect = 'ok' and v_state = 'A7822') or (p_expect <> 'ok' and v_state = p_expect),
    case when (p_expect = 'ok' and v_state = 'A7822') or (p_expect <> 'ok' and v_state = p_expect) then null
         else 'күтілген ' || p_expect || ', келді ' || v_state || ' ' || v_msg end);
end $f$;

-- Қысқа көмекшілер
create function pg_temp.acc(n int) returns uuid language sql as $f$ select id from public.accounts where telegram_id = 999999990000000 + n $f$;
create function pg_temp.gid(p text) returns uuid language sql as $f$ select id from public.guilds where slug = p $f$;
create function pg_temp.app(n int, p text) returns uuid language sql as $f$
  select a.id from public.guild_applications a where a.account_id = pg_temp.acc(n) and a.guild_id = pg_temp.gid(p) order by (a.status = 'pending') desc, a.created_at desc, a.id limit 1 $f$;  -- бір транзакцияда now() бірдей: алдымен қаралмағаны

-- ===================== 3-кезең тесттері =====================
create function pg_temp.tid(p text) returns uuid language sql as $f$ select id from public.tournaments where slug = p $f$;
create function pg_temp.reg(p_t text, p_g text) returns uuid language sql as $f$
  select id from public.tournament_registrations where tournament_id = pg_temp.tid(p_t) and guild_id = pg_temp.gid(p_g) order by created_at desc, id limit 1 $f$;
create function pg_temp.join_guild(n int, g text) returns void language plpgsql as $f$
begin
  perform public.a782_ensure_account(999999990000000 + n, 'Player ' || n, null);
  perform public.a782_apply_to_guild(pg_temp.acc(n), pg_temp.gid(g), '');
  perform public.a782_decide_application(null, 'owner', pg_temp.app(n, g), true);
end $f$;

select pg_temp.is_true('0. Тест Telegram ID-лері базада жоқ (101–112)', $$not exists (select 1 from public.accounts where telegram_id between 999999990000101 and 999999990000112)$$);
select pg_temp.ok('0а. Тест ойындары', $$insert into public.games (slug, name, sort_order) values ('test3-ff', 'Test3 FF', 9000), ('test3-so', 'Test3 SO', 9001)$$);
select pg_temp.ok('0б. Гильдиялар: F1, F2, F3 (Test3 FF), S1 (Test3 SO)', $$select public.a782_create_guild(null, 'test3-f1', 'Test3 F1', 'Test3 FF', '', '', '', 999999990000101, 'L101', ''),
  public.a782_create_guild(null, 'test3-f2', 'Test3 F2', 'Test3 FF', '', '', '', 999999990000102, 'L102', ''),
  public.a782_create_guild(null, 'test3-f3', 'Test3 F3', 'Test3 FF', '', '', '', 999999990000107, 'L107', ''),
  public.a782_create_guild(null, 'test3-s1', 'Test3 S1', 'Test3 SO', '', '', '', 999999990000103, 'L103', '')$$);
select pg_temp.ok('0в. Мүшелер: 104,105 → F1; 106 → F2; 108 → F3; 104 → S1 (басқа ойын)', $$select pg_temp.join_guild(104, 'test3-f1'), pg_temp.join_guild(105, 'test3-f1'), pg_temp.join_guild(106, 'test3-f2'), pg_temp.join_guild(108, 'test3-f3'), pg_temp.join_guild(104, 'test3-s1')$$);

-- А. Ойындар арасындағы шекара
select pg_temp.is_true('А1. Бір ойыншы әртүрлі ойындардың гильдияларында бола алады', $$(select count(*) from public.guild_members where account_id = pg_temp.acc(104) and left_at is null) = 2$$);
select pg_temp.fails('А2. Бір ойын бойынша екінші гильдияға кіре алмайды', $$select public.a782_apply_to_guild(pg_temp.acc(104), pg_temp.gid('test3-f2'), ''), public.a782_decide_application(null, 'owner', pg_temp.app(104, 'test3-f2'), true)$$, '23505');
select pg_temp.fails('А3. Гильдияның ойынын басқа ойынға ауыстыруға болмайды', $$update public.guilds set game = 'Test3 SO' where slug = 'test3-f1'$$, '23514');
select pg_temp.ok('А4. Ойынның атауын өзгерту каскадпен өтеді', $$update public.games set name = 'Test3 FF R' where slug = 'test3-ff'$$);
select pg_temp.is_true('А5. Атау өзгергенде гильдия мен мүшелер сол ойында қалды', $$(select game from public.guilds where slug = 'test3-f1') = 'Test3 FF R' and not exists (select 1 from public.guild_members where guild_id = pg_temp.gid('test3-f1') and game <> 'Test3 FF R')$$);
select pg_temp.ok('А6. Атауды қайтару', $$update public.games set name = 'Test3 FF' where slug = 'test3-ff'$$);

-- Б. Турнир құру және мәртебе
select pg_temp.ok('Б1. Иесі турнир құрады (жоба)', $$select public.a782_admin_save_tournament(null, null, 'test3-cup', 'Test3 Cup', 'test3-ff', 'Сипат', 'Ереже', 'Жүлде', 2, 2, 3, 1, null, null, now() + interval '1 day', null)$$);
select pg_temp.fails('Б2. Белгісіз ойынмен турнир құрылмайды', $$select public.a782_admin_save_tournament(null, null, 'test3-x', 'Test3 X', 'no-such-game', '', '', '', null, 1, 5, 2, null, null, now() + interval '1 day', null)$$, 'P0002');
select pg_temp.fails('Б3. Құрам шегі min > max қабылданбайды', $$select public.a782_admin_save_tournament(null, null, 'test3-y', 'Test3 Y', 'test3-ff', '', '', '', null, 5, 2, 0, null, null, now() + interval '1 day', null)$$, '23514');
select pg_temp.is_true('Б4. Жоба ашық тізімде жоқ', $$jsonb_array_length(public.a782_tournament_list('test3-ff')) = 0$$);
select pg_temp.fails('Б5. Жобаға тіркелуге болмайды', $$select public.a782_register_guild(pg_temp.acc(101), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1'))$$, 'P0002');
select pg_temp.fails('Б6. Тікелей аяқтауға болмайды', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'finished')$$, 'P0001');
select pg_temp.ok('Б7. Тіркеуді ашу', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'registration')$$);
select pg_temp.fails('Б8. Турнирдің ойынын ауыстыруға болмайды', $$update public.tournaments set game = 'Test3 SO' where slug = 'test3-cup'$$, '23514');

-- В. Тіркеу
select pg_temp.fails('В1. Басқа ойынның гильдиясы тіркелмейді', $$select public.a782_register_guild(pg_temp.acc(103), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-s1'))$$, '23514');
select pg_temp.fails('В2. Тікелей енгізуде де ойын сәйкестігі FK-мен тексеріледі', $$insert into public.tournament_registrations (tournament_id, guild_id, game, registered_by) values (pg_temp.tid('test3-cup'), pg_temp.gid('test3-s1'), 'Test3 SO', pg_temp.acc(103))$$, '23503');
select pg_temp.fails('В3. Бөтен басшы тіркей алмайды', $$select public.a782_register_guild(pg_temp.acc(103), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1'))$$, '42501');
select pg_temp.ok('В4. F1, F2, F3 тіркеледі', $$select public.a782_register_guild(pg_temp.acc(101), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1')),
  public.a782_register_guild(pg_temp.acc(102), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f2')),
  public.a782_register_guild(pg_temp.acc(107), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f3'))$$);
select pg_temp.fails('В5. Қайта тіркеу', $$select public.a782_register_guild(pg_temp.acc(101), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1'))$$, '23505');

-- Г. Құрам
select pg_temp.fails('Г1. Басқа гильдияның мүшесі құрамға кірмейді', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(106)], '{}')$$, '23514');
select pg_temp.fails('Г2. Қайталанған ойыншы', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(104)])$$, '22023');
select pg_temp.fails('Г3. Негізгі құрам шектен аз', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101)], '{}')$$, '22023');
select pg_temp.fails('Г4. Қосалқы шектен көп', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(105), pg_temp.acc(102)])$$, '22023');
select pg_temp.fails('Г5. Бөтен басшы құрамды өзгерте алмайды', $$select public.a782_set_roster(pg_temp.acc(102), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], '{}')$$, '42501');
select pg_temp.ok('Г6. F1 құрамы: 101, 104 + қосалқы 105', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(105)])$$);
select pg_temp.ok('Г7. Құрамды ауыстыру ескісін алып тастайды', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(105)])$$);
select pg_temp.is_true('Г8. Белсенді құрамда дәл 3 адам', $$(select count(*) from public.tournament_roster where registration_id = pg_temp.reg('test3-cup', 'test3-f1') and removed_at is null) = 3$$);
select pg_temp.ok('Г9. Гильдиядан шыққан 105 құрамнан автоматты алынады', $$select public.a782_manage_member(pg_temp.acc(101), 'guild_leader', pg_temp.gid('test3-f1'), pg_temp.acc(105), 'remove', 'Тест шығару')$$);
select pg_temp.is_true('Г10. 105 құрамда жоқ', $$not exists (select 1 from public.tournament_roster where account_id = pg_temp.acc(105) and removed_at is null)$$);

-- Д. Иесінің шешімі және орын саны
select pg_temp.ok('Д1. Құрамсыз F2 қабылданады (құрам міндетті емес)', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f2'), true)$$);
select pg_temp.ok('Д2. F1 қабылданады', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f1'), true)$$);
select pg_temp.ok('Д3. F3 құрамы (міндетті емес, бірақ сақталады)', $$select public.a782_set_roster(pg_temp.acc(107), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f3'), array[pg_temp.acc(107), pg_temp.acc(108)], '{}')$$);
select pg_temp.is_true('Д4. F2 құрамсыз қабылданған', $$(select status from public.tournament_registrations where id = pg_temp.reg('test3-cup', 'test3-f2')) = 'approved' and not exists (select 1 from public.tournament_roster where registration_id = pg_temp.reg('test3-cup', 'test3-f2') and removed_at is null)$$);
select pg_temp.fails('Д5. Орын қалмаса (max 2) F3 қабылданбайды', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f3'), true)$$, 'P0001');
select pg_temp.ok('Д5а. Иесі F3-ті қабылдамайды', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f3'), false)$$);
select pg_temp.is_true('Д5б. Қабылданбаған F3 құрамы босатылды', $$not exists (select 1 from public.tournament_roster where registration_id = pg_temp.reg('test3-cup', 'test3-f3') and removed_at is null)$$);
select pg_temp.fails('Д6. Шектен аз max_guilds қойылмайды', $$select public.a782_admin_save_tournament(null, pg_temp.tid('test3-cup'), 'test3-cup', 'Test3 Cup', 'test3-ff', '', '', '', 1, 2, 3, 1, null, null, now() + interval '1 day', null)$$, 'P0001');

-- Е. Басталу және нәтиже
select pg_temp.ok('Е1. Турнир басталады', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'ongoing')$$);
select pg_temp.is_true('Е2. Шешімсіз F3 автоматты қабылданбады', $$(select status from public.tournament_registrations where id = pg_temp.reg('test3-cup', 'test3-f3')) = 'rejected'$$);
select pg_temp.fails('Е3. Басталғаннан кейін тіркелмейді', $$select public.a782_register_guild(pg_temp.acc(107), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f3'))$$, 'P0001');
select pg_temp.fails('Е4. Басталғаннан кейін қайтарып алынбайды', $$select public.a782_withdraw_registration(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'))$$, 'P0001');
select pg_temp.fails('Е5. Нәтижеде басқа ойынның гильдиясы — тоқтатылады', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-s1'), 'place', 1)))$$, '23514');
select pg_temp.fails('Е6. Нәтижеде қабылданбаған гильдия — тоқтатылады', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f3'), 'place', 1)))$$, '23514');
select pg_temp.fails('Е7. Қайталанған орын', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test3-f2'), 'place', 1)))$$, '22023');
select pg_temp.fails('Е8. Тікелей енгізуде басқа ойынның гильдиясы FK-мен тоқтатылады', $$insert into public.tournament_results (tournament_id, guild_id, game, place) values (pg_temp.tid('test3-cup'), pg_temp.gid('test3-s1'), 'Test3 SO', 9)$$, '23503');
select pg_temp.ok('Е9. Нәтиже: F1 — 1, F2 — 2', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test3-f2'), 'place', 2)))$$);
select pg_temp.is_true('Е10. Турнир аяқталды, нәтиже ойынмен сақталды', $$(select status from public.tournaments where id = pg_temp.tid('test3-cup')) = 'finished' and (select count(*) from public.tournament_results where tournament_id = pg_temp.tid('test3-cup') and game = 'Test3 FF') = 2$$);
select pg_temp.fails('Е11. Аяқталған турнирді болдырмауға болмайды', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'cancelled')$$, 'P0001');
select pg_temp.is_true('Е12. Нәтиже енгізу ұпай бермейді (формула бекітілмеген)', $$not exists (select 1 from public.rating_events where tournament_id = pg_temp.tid('test3-cup'))$$);

-- Ж. Рейтинг формуласы: тек иесі бекіткеннен кейін
select pg_temp.fails('Ж1. Формуласыз ұпай берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup'))$$, 'P0001');
select pg_temp.fails('Ж2. Өсетін орын кестесі қабылданбайды', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[10,20],"participation":1,"min_guilds":2}', '')$$, '23514');
select pg_temp.fails('Ж3. Артық кілт қабылданбайды', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[20,10],"participation":1,"min_guilds":2,"bonus":5}', '')$$, '23514');
select pg_temp.fails('Ж3а. match_win шектен тыс', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[20,10],"participation":1,"min_guilds":2,"match_win":1001}', '')$$, '23514');
select pg_temp.fails('Ж4. Бөлшек ұпай қабылданбайды', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[20.5,10],"participation":1,"min_guilds":2}', '')$$, '23514');
select pg_temp.ok('Ж5. Жоба нұсқасы сақталады (v1)', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[100,60],"participation":10,"min_guilds":2}', 'Тест')$$);
select pg_temp.fails('Ж6. Жоба нұсқасымен ұпай берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup'))$$, 'P0001');
select pg_temp.ok('Ж7. Иесі бекітеді', $$select public.a782_admin_approve_rating_formula(null, (select id from public.rating_formulas where game = 'Test3 FF' and version = 1))$$);
select pg_temp.is_true('Ж8. Ұпай беріледі: 2 орын + 2 қатысу', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup')) = 4$$);
select pg_temp.fails('Ж9. Қайта берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup'))$$, 'P0001');
select pg_temp.is_true('Ж10. Оқиғалар осы ойынмен және формуламен жазылды', $$(select count(*) from public.rating_events where tournament_id = pg_temp.tid('test3-cup') and game = 'Test3 FF' and formula_id is not null) = 4$$);
select pg_temp.ok('Ж11. Екінші нұсқа бекітілгенде біріншісі retired', $$select public.a782_admin_approve_rating_formula(null, public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[50],"participation":0,"min_guilds":3}', ''))$$);
select pg_temp.is_true('Ж12. Бір ойында бір ғана бекітілген формула', $$(select string_agg(version || status, ',' order by version) from public.rating_formulas where game = 'Test3 FF') = '1retired,2approved'$$);

-- З. Тәуелсіз рейтинг
select pg_temp.fails('З1. Басқа ойынның гильдиясына осы ойынның рейтингі жазылмайды (FK)', $$insert into public.rating_events (guild_id, game, kind, points, reason) values (pg_temp.gid('test3-s1'), 'Test3 FF', 'manual_adjustment', 5, 'Тест')$$, '23503');
select pg_temp.fails('З2. Басқа ойынның турниріне байланған оқиға жазылмайды (FK)', $$insert into public.rating_events (guild_id, game, kind, points, tournament_id, reason) values (pg_temp.gid('test3-s1'), 'Test3 SO', 'participation', 5, pg_temp.tid('test3-cup'), 'Тест')$$, '23503');
select pg_temp.ok('З3. S1-ге өз ойынында 500 ұпай', $$insert into public.rating_events (guild_id, game, kind, points, reason) values (pg_temp.gid('test3-s1'), 'Test3 SO', 'manual_adjustment', 500, 'Тест түзету')$$);
select pg_temp.is_true('З4. FF рейтингі: тек F1 (110) және F2 (70); S1 жоқ', $$(select string_agg((e->>'slug') || ':' || (e->>'points') || ':' || (e->>'rank'), ',' order by (e->>'rank')::int) from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e) = 'test3-f1:110:1,test3-f2:70:2'$$);
select pg_temp.is_true('З5. SO рейтингі: тек S1, FF ұпайлары әсер етпеді', $$(select string_agg((e->>'slug') || ':' || (e->>'points'), ',') from jsonb_array_elements(public.a782_game_rating('test3-so')->'entries') e) = 'test3-s1:500'$$);
select pg_temp.is_true('З6. Ұпайсыз F3 рейтингте жоқ (жалған нөл орындар көрсетілмейді)', $$position('test3-f3' in public.a782_game_rating('test3-ff')::text) = 0$$);
select pg_temp.is_true('З7. Каталогта тек осы ойынның гильдиялары, ұпай осы ойыннан', $$(select string_agg((g->>'slug') || ':' || (g->>'points'), ',' order by g->>'slug') from jsonb_array_elements(public.a782_game_guilds('test3-ff')->'guilds') g) = 'test3-f1:110,test3-f2:70,test3-f3:0'$$);
select pg_temp.is_true('З8. SO каталогында FF гильдиясы жоқ', $$(select string_agg(g->>'slug', ',') from jsonb_array_elements(public.a782_game_guilds('test3-so')->'guilds') g) = 'test3-s1'$$);
select pg_temp.ok('З9. F2-ге 8 күн бұрынғы ескі ұпай (орын өзгерісін тексеру)', $$insert into public.rating_events (guild_id, game, kind, points, reason, created_at) values (pg_temp.gid('test3-f2'), 'Test3 FF', 'manual_adjustment', 1000, 'Ескі түзету', now() - interval '8 days')$$);
select pg_temp.is_true('З10. Орын өзгерісі: F2 бұрын да 1 (0), F1 жаңа (null)', $$(select string_agg((e->>'slug') || ':' || (e->>'rank') || ':' || coalesce(e->>'prev_rank', '-') || ':' || coalesce(e->>'change', '-'), ',' order by (e->>'rank')::int) from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e) = 'test3-f2:1:1:0,test3-f1:2:-:-'$$);
select pg_temp.is_true('З11. Ойындар тізімі: тест ойындары, FF формуласы v2', $$exists (select 1 from jsonb_array_elements(public.a782_game_list()) g where g->>'slug' = 'test3-ff' and (g->>'formula_version')::int = 2 and (g->>'guilds')::int = 3 and (g->>'tournaments')::int = 1)$$);
select pg_temp.fails('З12. Мұрағаттағы/жоқ ойынның рейтингі', $$select public.a782_game_rating('no-such-game')$$, 'P0002');

-- И. Оқу беттері және құпиялылық
select pg_temp.is_true('И1. Турнир беті: F1 басшысы өз құрамын көреді, Telegram ID жоқ', $$(public.a782_tournament_detail('test3-cup', pg_temp.acc(101))->'my'->'guild'->>'slug') = 'test3-f1' and position('99999999000' in public.a782_tournament_detail('test3-cup', pg_temp.acc(101))::text) = 0$$);
select pg_temp.is_true('И2. Басқа ойынның басшысына «my» блогы берілмейді', $$public.a782_tournament_detail('test3-cup', pg_temp.acc(103))->'my' = 'null'::jsonb$$);
select pg_temp.is_true('И3. Нәтиже мен «ұпай берілді» белгісі көрінеді', $$jsonb_array_length(public.a782_tournament_detail('test3-cup', null)->'results') = 2 and (public.a782_tournament_detail('test3-cup', null)->>'rating_awarded')::boolean$$);
select pg_temp.is_true('И4. Иесінің панелі: тіркеулер мен формулалар', $$jsonb_array_length(public.a782_admin_tournaments('test3-ff')->'tournaments'->0->'registrations') = 3 and jsonb_array_length(public.a782_admin_tournaments('test3-ff')->'formulas') = 2$$);
select pg_temp.denied('И5. anon рейтинг функциясын шақыра алмайды', 'anon', $$select public.a782_game_rating('test3-ff')$$);
select pg_temp.denied('И6. authenticated формулаларды оқи алмайды', 'authenticated', $$select * from public.rating_formulas$$);
select pg_temp.denied('И7. authenticated турнир құра алмайды', 'authenticated', $$select public.a782_admin_save_tournament(null, null, 'test3-z', 'Test3 Z', 'test3-ff', '', '', '', null, 1, 5, 2, null, null, now() + interval '1 day', null)$$);
select pg_temp.is_true('И8. Барлық жазу әрекеттері журналда', $$(select count(*) from public.audit_log where entity_type in ('tournament', 'rating_formula') and entity_id in (pg_temp.tid('test3-cup')::text, (select id::text from public.rating_formulas where game = 'Test3 FF' and version = 1))) >= 10$$);

-- К. Иесі гильдияны тізімнен қосады, матчтар гильдияға есептеледі
select pg_temp.ok('К1. Екінші турнир (max 2)', $$select public.a782_admin_save_tournament(null, null, 'test3-cup2', 'Test3 Cup 2', 'test3-ff', '', 'Ойыншы саны: 2–3', '', 2, 1, 5, 2, null, null, now() + interval '2 days', null)$$);
select pg_temp.ok('К1а. Тіркеуді ашу', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup2'), 'registration')$$);
select pg_temp.fails('К2. Басқа ойынның гильдиясы қосылмайды', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-s1'))$$, '23514');
select pg_temp.ok('К3. F1 және F2 тікелей қосылады', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1')), public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f2'))$$);
select pg_temp.fails('К4. Қайта қосу', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'))$$, '23505');
select pg_temp.fails('К5. Орын қалмаса F3 қосылмайды', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f3'))$$, 'P0001');
select pg_temp.is_true('К6. Қосылғандар бірден қабылданған', $$(select count(*) from public.tournament_registrations where tournament_id = pg_temp.tid('test3-cup2') and status = 'approved') = 2$$);
select pg_temp.fails('К7. Басталмаған турнирге матч енгізілмейді', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f2'), 1, 0, '')$$, 'P0001');
select pg_temp.ok('К8. Турнир басталады (құрамсыз)', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup2'), 'ongoing')$$);
select pg_temp.fails('К9. Басталған турнирге гильдия қосылмайды', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f3'))$$, 'P0001');
select pg_temp.fails('К10. Басқа ойынның гильдиясымен матч', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-s1'), 1, 0, '')$$, '23514');
select pg_temp.fails('К11. Турнирге қабылданбаған гильдиямен матч', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f3'), 1, 0, '')$$, '23514');
select pg_temp.fails('К12. Гильдия өзімен ойнамайды', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f1'), 1, 0, '')$$, '22023');
select pg_temp.fails('К13. Тікелей енгізуде басқа ойын FK-мен тоқтатылады', $$insert into public.tournament_matches (tournament_id, game, guild_a, guild_b, score_a, score_b) values (pg_temp.tid('test3-cup2'), 'Test3 FF', pg_temp.gid('test3-f1'), pg_temp.gid('test3-s1'), 1, 0)$$, '23503');
select pg_temp.ok('К14. Матчтар: F1 3:1 F2, F2 2:2 F1, F2 5:0 F1', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f2'), 3, 1, '1-тур'),
  public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f2'), pg_temp.gid('test3-f1'), 2, 2, '2-тур'),
  public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f2'), pg_temp.gid('test3-f1'), 5, 0, 'қате')$$);
select pg_temp.ok('К15. Қате матч өшіріледі', $$select public.a782_admin_delete_match(null, (select id from public.tournament_matches where round = 'қате'))$$);
select pg_temp.is_true('К16. Турнир кестесі: F1 1-1-0, F2 0-1-1', $$(select string_agg((e->>'slug') || ':' || (e->>'wins') || '-' || (e->>'draws') || '-' || (e->>'losses'), ',') from jsonb_array_elements(public.a782_tournament_detail('test3-cup2', null)->'standings') e) = 'test3-f1:1-1-0,test3-f2:0-1-1'
  and jsonb_array_length(public.a782_tournament_detail('test3-cup2', null)->'matches') = 2$$);
select pg_temp.is_true('К17. Рейтинг пен каталогта жеңіс/тең/жеңіліс (тек осы ойын)', $$(select (e->>'wins') || '-' || (e->>'draws') || '-' || (e->>'losses') from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e where e->>'slug' = 'test3-f1') = '1-1-0'
  and (select g->>'losses' from jsonb_array_elements(public.a782_game_guilds('test3-ff')->'guilds') g where g->>'slug' = 'test3-f2') = '1'
  and (select g->>'wins' from jsonb_array_elements(public.a782_game_guilds('test3-so')->'guilds') g where g->>'slug' = 'test3-s1') = '0'$$);
select pg_temp.is_true('К18. Иесінің панелі: матчтар және қосуға болатын гильдиялар (тек осы ойын)', $$jsonb_array_length((select t from jsonb_array_elements(public.a782_admin_tournaments('test3-ff')->'tournaments') t where t->>'slug' = 'test3-cup2')->'matches') = 2
  and position('test3-s1' in (public.a782_admin_tournaments('test3-ff')->'guilds')::text) = 0 and jsonb_array_length(public.a782_admin_tournaments('test3-ff')->'guilds') = 3$$);
select pg_temp.ok('К19. Нәтиже: F1 — 1, F2 — 2', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup2'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test3-f2'), 'place', 2)))$$);
select pg_temp.fails('К20. Аяқталған турнирдің матчы өшірілмейді', $$select public.a782_admin_delete_match(null, (select id from public.tournament_matches where round = '1-тур'))$$, 'P0001');
select pg_temp.ok('К21. v3 формула match_win: 15 бекітіледі', $$select public.a782_admin_approve_rating_formula(null, public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[30,20],"participation":0,"min_guilds":2,"match_win":15}', ''))$$);
select pg_temp.is_true('К22. Ұпай: 2 орын + 1 жеңіс оқиғасы', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup2')) = 3$$);
select pg_temp.is_true('К23. Жеңіс ұпайы F1-ге (15), марапат жазылды', $$(select sum(points) from public.rating_events where tournament_id = pg_temp.tid('test3-cup2') and kind = 'verified_activity' and guild_id = pg_temp.gid('test3-f1')) = 15
  and (select events from public.tournament_awards where tournament_id = pg_temp.tid('test3-cup2')) = 3$$);
select pg_temp.fails('К24. Қайта марапатталмайды', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup2'))$$, 'P0001');
select pg_temp.denied('К25. authenticated матч енгізе алмайды', 'authenticated', $$select public.a782_admin_record_match(null, null, null, null, 1, 0, '')$$);
update public.guilds set banner_url = 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || id || '/banner-' || md5(slug) || '.png' where slug in ('test3-f1', 'test3-f3');
select pg_temp.is_true('К26. TOP 3 карточкасында гильдияның нақты баннері (рейтинг API)', $$(select e->>'banner_url' from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e where e->>'slug' = 'test3-f1') like '%/guilds/' || pg_temp.gid('test3-f1') || '/banner-%'$$);
select pg_temp.is_true('К27. Баннер тек 1–3 орынға беріледі', $$not exists (select 1 from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e where (e->>'rank')::int > 3 and e->>'banner_url' is not null)$$);

-- Нәтиже: әдейі қате ретінде көрсетіледі, сондықтан ештеңе сақталмайды
do $$
declare v_total int; v_passed int; v_failed text;
begin
  select count(*), count(*) filter (where ok) into v_total, v_passed from t_results;
  select string_agg(name || ' → ' || coalesce(detail, ''), ' | ' order by n) into v_failed from t_results where not ok;
  if v_passed = v_total then
    raise exception 'DRY_RUN НӘТИЖЕСІ: ✅ %/% тест өтті. Ештеңе сақталмады — бұл хабар әдейі шығарылады.', v_passed, v_total;
  else
    raise exception 'DRY_RUN НӘТИЖЕСІ: ❌ %/% өтті. Өтпегендері: %', v_passed, v_total, v_failed;
  end if;
end $$;

-- Қосымша сақтандыру
rollback;
