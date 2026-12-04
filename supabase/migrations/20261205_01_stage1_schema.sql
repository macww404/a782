-- =====================================================================
-- A782 DIGITAL — 1-кезең: Supabase деректер құрылымы
-- ---------------------------------------------------------------------
-- * Тек ЖАҢА кестелер қосылады. Бұрынғы 5 кесте мен олардың деректеріне тимейді.
-- * Бір ғана өзгеріс бар нысанға: claim_daily_cosmetic функциясының search_path-ы бекітіледі.
-- * Барлығы бір транзакцияда: бір қате шықса, ештеңе сақталмайды.
-- * Әр кестеде RLS қосулы, anon/authenticated рөлдеріне құқық берілмейді.
--   Деректерді тек сервер (құпия кілтпен) оқиды және жазады.
-- * Бірде-бір гильдия, турнир не жаңалық жазылмайды — кестелер бос құрылады.
-- =====================================================================

begin;

-- ---------- Ортақ функциялар ----------

-- updated_at өрісін автоматты жаңарту
create or replace function public.a782_set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Журнал кестелерін өзгертуге/өшіруге тыйым (рейтинг пен әрекет тарихы жалған болмауы үшін)
create or replace function public.a782_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Кесте % тек толықтырылады: жазбаны өзгертуге не өшіруге болмайды', tg_table_name;
end;
$$;

-- ---------- 1. Бірыңғай аккаунттар ----------
create table public.accounts (
  id              uuid primary key default gen_random_uuid(),
  telegram_id     bigint unique,
  legacy_site_id  text unique check (legacy_site_id ~ '^[a-f0-9]{8,64}$'),
  email           text check (email is null or (length(email) <= 120 and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')),
  display_name    text not null check (length(btrim(display_name)) between 1 and 40),
  status          text not null default 'active' check (status in ('active', 'blocked')),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check (telegram_id is not null or legacy_site_id is not null)
);
create unique index accounts_email_lower_key on public.accounts (lower(email)) where email is not null;

-- ---------- 2. Гильдиялар ----------
create table public.guilds (
  id                 uuid primary key default gen_random_uuid(),
  slug               text not null unique check (slug ~ '^[a-z0-9]([a-z0-9-]{1,38}[a-z0-9])$'),
  name               text not null check (length(btrim(name)) between 2 and 60),
  game               text not null check (length(btrim(game)) between 1 and 60),
  description        text not null default '' check (length(description) <= 2000),
  logo_url           text check (logo_url is null or logo_url ~ '^https://'),
  banner_url         text check (banner_url is null or banner_url ~ '^https://'),
  accent_color       text check (accent_color is null or accent_color ~ '^#[0-9A-Fa-f]{6}$'),
  telegram_url       text check (telegram_url is null or telegram_url ~ '^https://t\.me/[A-Za-z0-9_+/-]+$'),
  status             text not null default 'active' check (status in ('active', 'suspended', 'hidden', 'archived')),
  suspended_reason   text check (suspended_reason is null or length(btrim(suspended_reason)) between 3 and 500),
  suspended_until    timestamptz,
  created_by         uuid references public.accounts (id) on delete restrict,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  -- Тоқтатылған гильдияда себеп міндетті; басқа мәртебеде себеп пен мерзім болмайды
  check ((status = 'suspended') = (suspended_reason is not null)),
  check (status = 'suspended' or suspended_until is null),
  -- Мүшелердің ойын бағанын гильдиямен байланыстыру үшін
  unique (id, game)
);
create unique index guilds_name_lower_key on public.guilds (lower(name));

-- ---------- 2а. Одаққа қосылу/шығу тарихы ----------
-- Әр қосылу — жаңа жол. Шыққанда left_at жазылады, жол өшірілмейді.
-- Шыққан гильдияның турнир нәтижелері мен рейтинг жазбалары сақталады.
create table public.guild_alliance_memberships (
  id            uuid primary key default gen_random_uuid(),
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  joined_at     timestamptz not null default now(),
  left_at       timestamptz,
  join_note     text not null default '' check (length(join_note) <= 500),
  leave_reason  text check (leave_reason is null or length(btrim(leave_reason)) between 3 and 500),
  recorded_by   uuid references public.accounts (id) on delete restrict,
  check (left_at is null or left_at >= joined_at),
  check ((left_at is null) = (leave_reason is null))
);
-- Гильдия бір уақытта одаққа бір рет қана мүше
create unique index guild_alliance_active_key on public.guild_alliance_memberships (guild_id) where left_at is null;
create index guild_alliance_guild_idx on public.guild_alliance_memberships (guild_id, joined_at);

-- ---------- 3. Гильдия мүшелері (басшы да осында: role = 'leader') ----------
create table public.guild_members (
  id          uuid primary key default gen_random_uuid(),
  guild_id    uuid not null,
  game        text not null,
  account_id  uuid not null references public.accounts (id) on delete restrict,
  role        text not null default 'member' check (role in ('leader', 'deputy', 'member')),
  joined_at   timestamptz not null default now(),
  left_at     timestamptz,
  check (left_at is null or left_at >= joined_at),
  -- Гильдияның ойыны өзгерсе, мүшелерде де өзгереді
  foreign key (guild_id, game) references public.guilds (id, game) on update cascade on delete restrict
);
-- Бір аккаунт әр ойын бойынша тек бір белсенді гильдияда болады
create unique index guild_members_one_guild_per_game_key on public.guild_members (account_id, lower(btrim(game))) where left_at is null;
-- Бір адам бір гильдияда бір рет қана белсенді мүше бола алады
create unique index guild_members_active_key on public.guild_members (guild_id, account_id) where left_at is null;
-- Әр гильдияда ең көбі бір белсенді басшы (орынбасар бірнеше бола алады)
create unique index guild_members_one_leader_key on public.guild_members (guild_id) where role = 'leader' and left_at is null;
create index guild_members_account_idx on public.guild_members (account_id) where left_at is null;

-- ---------- 4. Гильдияға қосылу өтініштері ----------
create table public.guild_applications (
  id          uuid primary key default gen_random_uuid(),
  guild_id    uuid not null references public.guilds (id) on delete restrict,
  account_id  uuid not null references public.accounts (id) on delete restrict,
  message     text not null default '' check (length(message) <= 500),
  status      text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'withdrawn')),
  created_at  timestamptz not null default now(),
  decided_at  timestamptz,
  decided_by  uuid references public.accounts (id) on delete restrict,
  check ((status = 'pending') = (decided_at is null))
);
-- Бір гильдияға бір уақытта бір ғана күтудегі өтініш
create unique index guild_applications_pending_key on public.guild_applications (guild_id, account_id) where status = 'pending';

-- ---------- 5. Турнирлер (1-кезеңде тек тегін, сондықтан төлем өрісі жоқ) ----------
create table public.tournaments (
  id                       uuid primary key default gen_random_uuid(),
  slug                     text not null unique check (slug ~ '^[a-z0-9]([a-z0-9-]{1,58}[a-z0-9])$'),
  title                    text not null check (length(btrim(title)) between 3 and 100),
  game                     text not null check (length(btrim(game)) between 1 and 60),
  description              text not null default '' check (length(description) <= 4000),
  rules                    text not null default '' check (length(rules) <= 8000),
  prizes                   text not null default '' check (length(prizes) <= 2000),
  max_guilds               integer check (max_guilds is null or max_guilds between 2 and 256),
  registration_opens_at    timestamptz,
  registration_closes_at   timestamptz,
  starts_at                timestamptz not null,
  ends_at                  timestamptz,
  status                   text not null default 'draft' check (status in ('draft', 'registration', 'ongoing', 'finished', 'cancelled')),
  created_by               uuid references public.accounts (id) on delete restrict,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  check (registration_opens_at is null or registration_closes_at is null or registration_opens_at < registration_closes_at),
  check (registration_closes_at is null or registration_closes_at <= starts_at),
  check (ends_at is null or ends_at >= starts_at),
  unique (id, game)
);
create index tournaments_status_start_idx on public.tournaments (status, starts_at);

-- ---------- 6. Турнирге тіркелген гильдиялар ----------
create table public.tournament_registrations (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null,
  guild_id       uuid not null,
  game           text not null,
  registered_by  uuid not null references public.accounts (id) on delete restrict,
  status         text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'withdrawn')),
  created_at     timestamptz not null default now(),
  decided_at     timestamptz,
  decided_by     uuid references public.accounts (id) on delete restrict,
  unique (id, tournament_id, guild_id),
  -- Гильдия тек өз ойынындағы турнирге тіркеледі (ойын турнирден автоматты алынады)
  foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  foreign key (guild_id, game) references public.guilds (id, game) on update cascade on delete restrict
);
-- Бір гильдия бір турнирге бір рет қана белсенді тіркеле алады
create unique index tournament_registrations_active_key on public.tournament_registrations (tournament_id, guild_id) where status in ('pending', 'approved');

-- ---------- 6а. Турнирге қатысатын ойыншылар құрамы ----------
create table public.tournament_roster (
  id               uuid primary key default gen_random_uuid(),
  registration_id  uuid not null,
  tournament_id    uuid not null,
  guild_id         uuid not null,
  account_id       uuid not null references public.accounts (id) on delete restrict,
  slot             text not null default 'main' check (slot in ('main', 'substitute')),
  added_at         timestamptz not null default now(),
  removed_at       timestamptz,
  added_by         uuid references public.accounts (id) on delete restrict,
  check (removed_at is null or removed_at >= added_at),
  -- Құрам тек өз тіркеуіне, турниріне және гильдиясына сәйкес келеді
  foreign key (registration_id, tournament_id, guild_id)
    references public.tournament_registrations (id, tournament_id, guild_id) on delete restrict
);
-- Бір турнирде бір ойыншы тек бір гильдияның атынан
create unique index tournament_roster_one_guild_key on public.tournament_roster (tournament_id, account_id) where removed_at is null;
create index tournament_roster_registration_idx on public.tournament_roster (registration_id) where removed_at is null;

-- ---------- 7. Турнир нәтижелері ----------
create table public.tournament_results (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null references public.tournaments (id) on delete restrict,
  guild_id       uuid not null references public.guilds (id) on delete restrict,
  place          integer not null check (place >= 1),
  note           text not null default '' check (length(note) <= 500),
  recorded_by    uuid references public.accounts (id) on delete restrict,
  recorded_at    timestamptz not null default now(),
  unique (tournament_id, guild_id)
);

-- ---------- 8. Рейтинг оқиғалары (тек толықтырылады) ----------
create table public.rating_events (
  id             bigint generated always as identity primary key,
  guild_id       uuid not null references public.guilds (id) on delete restrict,
  kind           text not null check (kind in ('tournament_place', 'participation', 'verified_activity', 'manual_adjustment')),
  points         integer not null check (points <> 0 and points between -10000 and 10000),
  tournament_id  uuid references public.tournaments (id) on delete restrict,
  reason         text not null check (length(btrim(reason)) between 3 and 300),
  created_by     uuid references public.accounts (id) on delete restrict,
  created_at     timestamptz not null default now(),
  check (kind not in ('tournament_place', 'participation') or tournament_id is not null)
);
create index rating_events_guild_idx on public.rating_events (guild_id, created_at);
-- Бір турнир үшін орын/қатысу ұпайы гильдияға бір-ақ рет беріледі (түзету — manual_adjustment арқылы)
create unique index rating_events_once_per_tournament_key on public.rating_events (guild_id, tournament_id, kind)
  where kind in ('tournament_place', 'participation');

-- Рейтинг тек осы оқиғалардан есептеледі (қолдан жазылған сан жоқ)
create view public.guild_ratings
with (security_invoker = true) as
select g.id as guild_id,
       g.slug,
       g.name,
       g.game,
       coalesce(sum(e.points), 0)::bigint as points,
       count(e.id) filter (where e.kind = 'tournament_place') as placements,
       count(e.id) filter (where e.kind = 'participation') as participations
from public.guilds g
left join public.rating_events e on e.guild_id = g.id
where g.status = 'active'
  and exists (select 1 from public.guild_alliance_memberships m where m.guild_id = g.id and m.left_at is null)
group by g.id;

-- ---------- 9. Жаңалықтар ----------
create table public.news (
  id            uuid primary key default gen_random_uuid(),
  title         text not null check (length(btrim(title)) between 3 and 140),
  body          text not null check (length(body) between 1 and 10000),
  status        text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  published_at  timestamptz,
  author_id     uuid references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (status <> 'published' or published_at is not null)
);
create index news_published_idx on public.news (published_at desc) where status = 'published';

-- ---------- 10. Шағымдар ----------
create table public.complaints (
  id                 uuid primary key default gen_random_uuid(),
  author_account_id  uuid references public.accounts (id) on delete restrict,
  target_type        text not null check (target_type in ('account', 'guild', 'tournament', 'other')),
  target_id          text check (target_id is null or length(target_id) <= 80),
  message            text not null check (length(btrim(message)) between 5 and 2000),
  status             text not null default 'open' check (status in ('open', 'in_review', 'resolved', 'rejected')),
  resolution         text not null default '' check (length(resolution) <= 2000),
  handled_by         uuid references public.accounts (id) on delete restrict,
  created_at         timestamptz not null default now(),
  resolved_at        timestamptz
);
create index complaints_status_idx on public.complaints (status, created_at);

-- ---------- 11. Әрекеттер тарихы (тек толықтырылады) ----------
create table public.audit_log (
  id                bigint generated always as identity primary key,
  actor_account_id  uuid references public.accounts (id) on delete restrict,
  actor_kind        text not null check (actor_kind in ('owner', 'guild_leader', 'system', 'bot')),
  action            text not null check (length(action) between 3 and 80),
  entity_type       text not null check (length(entity_type) between 2 and 40),
  entity_id         text check (entity_id is null or length(entity_id) <= 80),
  details           jsonb not null default '{}'::jsonb,
  created_at        timestamptz not null default now()
);
create index audit_log_created_idx on public.audit_log (created_at desc);
create index audit_log_entity_idx on public.audit_log (entity_type, entity_id);

-- ---------- Мүшенің ойынын гильдиядан алу ----------
create or replace function public.a782_member_game()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  select g.game into new.game from public.guilds g where g.id = new.guild_id;
  if new.game is null then raise exception 'Гильдия табылмады'; end if;
  return new;
end;
$$;

-- ---------- Құрамға тек гильдияның белсенді мүшесі қосылады ----------
create or replace function public.a782_roster_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.removed_at is null and not exists (
    select 1 from public.guild_members m
    where m.guild_id = new.guild_id and m.account_id = new.account_id and m.left_at is null
  ) then
    raise exception 'Ойыншы бұл гильдияның белсенді мүшесі емес';
  end if;
  return new;
end;
$$;

-- ---------- Тіркеуде ойын турнирден алынады ----------
create or replace function public.a782_registration_game()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  select t.game into new.game from public.tournaments t where t.id = new.tournament_id;
  if new.game is null then raise exception 'Турнир табылмады'; end if;
  return new;
end;
$$;

-- ---------- Белсенді гильдия басшысыз қалмайды (транзакция соңында тексеріледі) ----------
create or replace function public.a782_guild_leader_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare v_guild uuid; v_old_guild uuid;
begin
  -- Әр кестенің өрістеріне тек сол кестенің операциясында жүгінеміз
  if tg_table_name = 'guilds' then
    v_guild := new.id;
  elsif tg_table_name = 'guild_members' then
    if tg_op = 'DELETE' then
      v_guild := old.guild_id;
    else
      v_guild := new.guild_id;
      if tg_op = 'UPDATE' then
        if old.guild_id <> new.guild_id then
          v_old_guild := old.guild_id;
        end if;
      end if;
    end if;
  else
    return null;
  end if;

  if exists (select 1 from public.guilds g where g.id = v_guild and g.status = 'active')
     and not exists (select 1 from public.guild_members m
                      where m.guild_id = v_guild and m.role = 'leader' and m.left_at is null) then
    raise exception 'Белсенді гильдияның басшысы болуы керек (guild %)', v_guild;
  end if;

  -- Мүше басқа гильдияға ауыстырылса, ескі гильдия да тексеріледі
  if v_old_guild is not null then
    if exists (select 1 from public.guilds g where g.id = v_old_guild and g.status = 'active')
       and not exists (select 1 from public.guild_members m
                        where m.guild_id = v_old_guild and m.role = 'leader' and m.left_at is null) then
      raise exception 'Белсенді гильдияның басшысы болуы керек (guild %)', v_old_guild;
    end if;
  end if;
  return null;
end;
$$;

-- ---------- Басшылықты ауыстыру (бір транзакцияда, тарихқа жазылады) ----------
-- Ескі басшы орынбасар болады. Жаңа басшы гильдияның белсенді мүшесі болуы керек.
-- Тек сервер (service_role) шақыра алады; құқықты сервер өзі тексереді.
create or replace function public.a782_transfer_guild_leadership(
  p_guild_id uuid, p_new_leader uuid, p_actor uuid, p_actor_kind text, p_reason text
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_old uuid;
begin
  if p_actor_kind not in ('owner', 'guild_leader') then raise exception 'Рұқсат жоқ'; end if;
  if p_reason is null or length(btrim(p_reason)) < 3 then raise exception 'Себебін жазыңыз'; end if;
  -- Бір гильдияда екі ауыстыру қатар жүрмеуі үшін гильдия жолын бұғаттаймыз
  perform 1 from public.guilds where id = p_guild_id for update;
  if not found then raise exception 'Гильдия табылмады'; end if;
  select account_id into v_old from public.guild_members
   where guild_id = p_guild_id and role = 'leader' and left_at is null;
  if p_actor_kind = 'guild_leader' and v_old is distinct from p_actor then
    raise exception 'Басшылықты тек қазіргі басшы бере алады';
  end if;
  if v_old = p_new_leader then raise exception 'Бұл адам қазірдің өзінде басшы'; end if;
  if not exists (select 1 from public.guild_members
                  where guild_id = p_guild_id and account_id = p_new_leader and left_at is null) then
    raise exception 'Жаңа басшы гильдияның белсенді мүшесі емес';
  end if;
  update public.guild_members set role = 'deputy'
   where guild_id = p_guild_id and role = 'leader' and left_at is null;
  update public.guild_members set role = 'leader'
   where guild_id = p_guild_id and account_id = p_new_leader and left_at is null;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.leadership_transferred', 'guild', p_guild_id::text,
          jsonb_build_object('from', v_old, 'to', p_new_leader, 'reason', btrim(p_reason)));
end;
$$;

-- ---------- Триггерлер ----------
create trigger guild_members_game before insert on public.guild_members for each row execute function public.a782_member_game();
create trigger tournament_registrations_game before insert on public.tournament_registrations for each row execute function public.a782_registration_game();
create constraint trigger guild_members_leader_required after insert or update or delete on public.guild_members
  deferrable initially deferred for each row execute function public.a782_guild_leader_check();
create constraint trigger guilds_leader_required after insert or update of status on public.guilds
  deferrable initially deferred for each row execute function public.a782_guild_leader_check();
create trigger tournament_roster_check before insert or update on public.tournament_roster for each row execute function public.a782_roster_check();
create trigger accounts_updated_at    before update on public.accounts    for each row execute function public.a782_set_updated_at();
create trigger guilds_updated_at      before update on public.guilds      for each row execute function public.a782_set_updated_at();
create trigger tournaments_updated_at before update on public.tournaments for each row execute function public.a782_set_updated_at();
create trigger news_updated_at        before update on public.news        for each row execute function public.a782_set_updated_at();
create trigger rating_events_append_only before update or delete on public.rating_events for each row execute function public.a782_append_only();
create trigger audit_log_append_only     before update or delete on public.audit_log     for each row execute function public.a782_append_only();
create trigger rating_events_no_truncate before truncate on public.rating_events for each statement execute function public.a782_append_only();
create trigger audit_log_no_truncate     before truncate on public.audit_log     for each statement execute function public.a782_append_only();

-- ---------- Қауіпсіздік: RLS және құқықтар ----------
alter table public.accounts                 enable row level security;
alter table public.guilds                   enable row level security;
alter table public.guild_members            enable row level security;
alter table public.guild_alliance_memberships enable row level security;
alter table public.tournament_roster        enable row level security;
alter table public.guild_applications       enable row level security;
alter table public.tournaments              enable row level security;
alter table public.tournament_registrations enable row level security;
alter table public.tournament_results       enable row level security;
alter table public.rating_events            enable row level security;
alter table public.news                     enable row level security;
alter table public.complaints               enable row level security;
alter table public.audit_log                enable row level security;

revoke all on table
  public.accounts, public.guilds, public.guild_alliance_memberships, public.guild_members,
  public.guild_applications, public.tournament_roster,
  public.tournaments, public.tournament_registrations, public.tournament_results,
  public.rating_events, public.news, public.complaints, public.audit_log, public.guild_ratings
from anon, authenticated;

revoke all on function public.a782_set_updated_at() from public, anon, authenticated;
revoke all on function public.a782_append_only()   from public, anon, authenticated;
revoke all on function public.a782_member_game()   from public, anon, authenticated;
revoke all on function public.a782_roster_check()  from public, anon, authenticated;
revoke all on function public.a782_registration_game()  from public, anon, authenticated;
revoke all on function public.a782_guild_leader_check() from public, anon, authenticated;
revoke all on function public.a782_transfer_guild_leadership(uuid, uuid, uuid, text, text) from public, anon, authenticated;
grant execute on function public.a782_transfer_guild_leadership(uuid, uuid, uuid, text, text) to service_role;

-- Сервер (service_role) қажетті әрекеттерді орындай алады. Журналдарды тек толықтырады.
-- Supabase-тің әдепкі құқықтарына сүйенбеу үшін алдымен бәрі алынады, содан кейін тек керектері беріледі.
revoke all on table
  public.accounts, public.guilds, public.guild_alliance_memberships, public.guild_members,
  public.guild_applications, public.tournaments, public.tournament_registrations,
  public.tournament_roster, public.tournament_results, public.rating_events, public.news,
  public.complaints, public.audit_log, public.guild_ratings
from service_role;
revoke all on sequence public.rating_events_id_seq, public.audit_log_id_seq from service_role;
grant select, insert, update, delete on table
  public.accounts, public.guilds, public.guild_alliance_memberships, public.guild_members,
  public.guild_applications, public.tournaments, public.tournament_registrations,
  public.tournament_roster, public.tournament_results, public.news, public.complaints
to service_role;
grant select, insert on table public.rating_events, public.audit_log to service_role;
grant select on table public.guild_ratings to service_role;
grant usage, select on sequence public.rating_events_id_seq, public.audit_log_id_seq to service_role;

-- ---------- Бар функцияны қатайту (логикасы өзгермейді) ----------
alter function public.claim_daily_cosmetic(bigint) set search_path = '';

commit;
