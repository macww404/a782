-- =====================================================================
-- A782 DIGITAL — 1-кезең: СЫНАУ НҰСҚАСЫ (тесттер + ROLLBACK: ештеңе сақталмайды)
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

-- =====================================================================
-- A782 — 1-кезең: ШЕКТЕУЛЕР ТЕСТІ (тек DRY_RUN ішінде орындалады)
-- Уақытша тест деректерін жасап, ережелердің нақты жұмыс істейтінін тексереді.
-- Соңында әдейі қате шығарылады: транзакция ешқашан сақталмайды.
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;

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

-- Тест ID-лері: a1–a5 аккаунттар, g1–g3 гильдиялар, t1 турнир, r1/r3 тіркеулер
select pg_temp.ok('0. Тест аккаунттары', $$insert into public.accounts (id, telegram_id, display_name) values
  ('00000000-0000-4000-8000-0000000000a1', -990000000001, 'Test A1'),
  ('00000000-0000-4000-8000-0000000000a2', -990000000002, 'Test A2'),
  ('00000000-0000-4000-8000-0000000000a3', -990000000003, 'Test A3'),
  ('00000000-0000-4000-8000-0000000000a4', -990000000004, 'Test A4'),
  ('00000000-0000-4000-8000-0000000000a5', -990000000005, 'Test A5'),
  ('00000000-0000-4000-8000-0000000000a6', -990000000006, 'Test A6'),
  ('00000000-0000-4000-8000-0000000000a7', -990000000007, 'Test A7')$$);
select pg_temp.ok('0. Тест гильдиялары (2 × Free Fire, 1 × Standoff 2)', $$insert into public.guilds (id, slug, name, game) values
  ('00000000-0000-4000-8000-0000000000b1', 'test-g1', 'Test G1', 'Free Fire'),
  ('00000000-0000-4000-8000-0000000000b2', 'test-g2', 'Test G2', 'Free Fire'),
  ('00000000-0000-4000-8000-0000000000b3', 'test-g3', 'Test G3', 'Standoff 2')$$);
select pg_temp.ok('0. Гильдиялар одаққа қосылады', $$insert into public.guild_alliance_memberships (guild_id) values
  ('00000000-0000-4000-8000-0000000000b1'), ('00000000-0000-4000-8000-0000000000b2'), ('00000000-0000-4000-8000-0000000000b3')$$);
select pg_temp.ok('0. G1: басшы A1, мүше A2', $$insert into public.guild_members (guild_id, account_id, role) values
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a1', 'leader'),
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', 'member')$$);
select pg_temp.ok('0. G2 басшысы A6, G3 басшысы A7', $$insert into public.guild_members (guild_id, account_id, role) values
  ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a6', 'leader'),
  ('00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a7', 'leader')$$);
select pg_temp.ok('0. Логотип, баннер және түс сақталады', $$update public.guilds set logo_url = 'https://example.com/l.png', banner_url = 'https://example.com/b.png', accent_color = '#E11D48' where id = '00000000-0000-4000-8000-0000000000b1'$$);
select pg_temp.fails('0. Түс тек #RRGGBB форматында', $$update public.guilds set accent_color = 'red' where id = '00000000-0000-4000-8000-0000000000b1'$$, '23514');
select pg_temp.fails('0. Баннер тек https сілтемесі', $$update public.guilds set banner_url = 'http://example.com/b.png' where id = '00000000-0000-4000-8000-0000000000b1'$$, '23514');
select pg_temp.ok_now('0. Бастапқы күй commit-ке жарамды (әр белсенді гильдияда басшы бар)', $$select 1$$);
select pg_temp.is_true('0. Мүшенің ойыны гильдиядан автоматты алынды', $$(select game from public.guild_members where account_id = '00000000-0000-4000-8000-0000000000a2') = 'Free Fire'$$);

-- 1. Бір ойын бойынша екі гильдия
select pg_temp.fails('1а. Бір ойында екінші гильдияға кіру тоқтатылды', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a2')$$, '23505');
select pg_temp.ok('1б. Басқа ойындағы гильдияға кіруге болады', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a2')$$);

-- 2. Екі басшы, бірнеше орынбасар
select pg_temp.fails('2а. Бір гильдияда екінші басшы тоқтатылды', $$insert into public.guild_members (guild_id, account_id, role) values ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', 'leader')$$, '23505');
select pg_temp.ok('2б. Бірнеше орынбасар болады', $$insert into public.guild_members (guild_id, account_id, role) values
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', 'deputy'),
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a4', 'deputy')$$);
select pg_temp.fails('2в. Ескі officer рөлі қабылданбайды', $$insert into public.guild_members (guild_id, account_id, role) values ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a5', 'officer')$$, '23514');

-- 3. Басшылықты беру
select pg_temp.fails('3а. Мүше емес адамға басшылық берілмейді', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a5', '00000000-0000-4000-8000-0000000000a1', 'guild_leader', 'тест')$$, 'P0001');
select pg_temp.fails('3б. Басшы емес адам басшылықты бере алмайды', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', '00000000-0000-4000-8000-0000000000a2', 'guild_leader', 'тест')$$, 'P0001');
select pg_temp.fails('3в. Себепсіз ауыстыру тоқтатылды', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000a1', 'guild_leader', '')$$, 'P0001');
select pg_temp.ok('3г. Басшылық A1-ден A2-ге берілді', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000a1', 'guild_leader', 'тест: ауыстыру')$$);
select pg_temp.is_true('3д. A2 басшы, A1 орынбасар, басшы біреу, тарихқа жазылды', $$
  (select role from public.guild_members where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a2' and left_at is null) = 'leader'
  and (select role from public.guild_members where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a1' and left_at is null) = 'deputy'
  and (select count(*) from public.guild_members where guild_id = '00000000-0000-4000-8000-0000000000b1' and role = 'leader' and left_at is null) = 1
  and (select count(*) from public.audit_log where action = 'guild.leadership_transferred') = 1$$);

select pg_temp.ok_now('3е. Ауыстырудан кейін commit-те басшы біреу (тексеріс өтеді)', $$select 1$$);
select pg_temp.fails_now('3ж. Басшы кетсе, белсенді гильдия басшысыз қалмайды', $$update public.guild_members set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b1' and role = 'leader' and left_at is null$$, 'P0001');
select pg_temp.fails_now('3з. Басшыны орынбасар етіп, жаңа басшысыз қалдыруға болмайды', $$update public.guild_members set role = 'deputy' where guild_id = '00000000-0000-4000-8000-0000000000b1' and role = 'leader' and left_at is null$$, 'P0001');
select pg_temp.fails_now('3и. Белсенді гильдия басшысыз құрылмайды', $$insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-0000000000b4', 'test-g4', 'Test G4', 'Free Fire')$$, 'P0001');

-- 4. Турнир құрамы
select pg_temp.ok('4. Тест турнирі', $$insert into public.tournaments (id, slug, title, game, starts_at) values ('00000000-0000-4000-8000-0000000000c1', 'test-t1', 'Test Cup', 'Free Fire', now() + interval '1 day')$$);
select pg_temp.ok('4. G1 мен G2 (Free Fire) турнирге тіркелді', $$insert into public.tournament_registrations (id, tournament_id, guild_id, registered_by, status) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', 'approved'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a6', 'approved')$$);
select pg_temp.fails('4. Standoff 2 гильдиясы Free Fire турниріне тіркелмейді', $$insert into public.tournament_registrations (tournament_id, guild_id, registered_by) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a7')$$, '23503');
select pg_temp.is_true('4. Тіркеудің ойыны турнирден алынды', $$(select string_agg(distinct game, ',') from public.tournament_registrations) = 'Free Fire'$$);
select pg_temp.fails('4а. Бір гильдия бір турнирге екі рет тіркелмейді', $$insert into public.tournament_registrations (tournament_id, guild_id, registered_by) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2')$$, '23505');
select pg_temp.ok('4б. A2 G1 құрамында (негізгі), A3 қосалқы', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id, slot) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', 'main'),
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', 'substitute')$$);
select pg_temp.ok('4. A3 G1-ден шықты (құрамда қалды)', $$update public.guild_members set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a3' and left_at is null$$);
select pg_temp.ok('4. A3 G2-ге қосылды', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a3')$$);
select pg_temp.fails('4в. Бір турнирде екі гильдияның атынан қатысу тоқтатылды', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id) values ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a3')$$, '23505');
select pg_temp.fails('4г. Мүше емес ойыншы құрамға қосылмайды', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id) values ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a5')$$, 'P0001');
select pg_temp.ok('4. A5 G3-ке (Standoff 2) мүше болды', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a5')$$);
select pg_temp.fails('4д. Басқа гильдияның тіркеуімен қосылмайды', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id) values ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a5')$$, '23503');

-- 5–6. Одақтан шығу, қайта қосылу, нәтиже сақталуы
select pg_temp.ok('6. G1 турнирде 1-орын алды', $$insert into public.tournament_results (tournament_id, guild_id, place) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', 1)$$);
select pg_temp.ok('6. G1-ге 100 рейтинг ұпайы жазылды', $$insert into public.rating_events (guild_id, kind, points, tournament_id, reason) values ('00000000-0000-4000-8000-0000000000b1', 'tournament_place', 100, '00000000-0000-4000-8000-0000000000c1', 'Тест: 1-орын')$$);
select pg_temp.is_true('6а. G1 рейтингте 100 ұпаймен', $$exists (select 1 from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1' and points = 100)$$);
select pg_temp.fails('5а. Себепсіз шығу тоқтатылды', $$update public.guild_alliance_memberships set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b1' and left_at is null$$, '23514');
select pg_temp.ok('5б. G1 одақтан шықты', $$update public.guild_alliance_memberships set left_at = now(), leave_reason = 'Тест: шығу' where guild_id = '00000000-0000-4000-8000-0000000000b1' and left_at is null$$);
select pg_temp.is_true('5в. Шыққан G1 ағымдағы рейтингте көрінбейді', $$not exists (select 1 from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1')$$);
select pg_temp.is_true('6б. Шыққаннан кейін нәтиже мен 100 ұпай сақталды', $$(select count(*) from public.tournament_results where guild_id = '00000000-0000-4000-8000-0000000000b1') = 1
  and (select sum(points) from public.rating_events where guild_id = '00000000-0000-4000-8000-0000000000b1') = 100$$);
select pg_temp.ok('5г. G1 қайта қосылды', $$insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-0000000000b1')$$);
select pg_temp.fails('5д. Бір уақытта екі белсенді мүшелік тоқтатылды', $$insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-0000000000b1')$$, '23505');
select pg_temp.is_true('5е. Тарихта 2 жазба, рейтинг қайта көрінеді', $$(select count(*) from public.guild_alliance_memberships where guild_id = '00000000-0000-4000-8000-0000000000b1') = 2
  and exists (select 1 from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1' and points = 100)$$);
select pg_temp.fails('6в. Рейтинг жазбасын өзгерту тоқтатылды', $$update public.rating_events set points = 999$$, 'P0001');
select pg_temp.fails('6г. Рейтинг жазбасын өшіру тоқтатылды', $$delete from public.rating_events$$, 'P0001');
select pg_temp.fails('6д. Әрекеттер тарихын өшіру тоқтатылды', $$delete from public.audit_log$$, 'P0001');
select pg_temp.fails('6е. Нәтижесі бар гильдияны өшіру тоқтатылды', $$delete from public.guilds where id = '00000000-0000-4000-8000-0000000000b1'$$, '23503');

select pg_temp.fails('6ж. Бір турнир үшін орын ұпайы қайта берілмейді', $$insert into public.rating_events (guild_id, kind, points, tournament_id, reason) values ('00000000-0000-4000-8000-0000000000b1', 'tournament_place', 50, '00000000-0000-4000-8000-0000000000c1', 'Қайталау')$$, '23505');
select pg_temp.ok('6з. Қате ұпай тек жеке түзету жазбасымен өзгереді', $$insert into public.rating_events (guild_id, kind, points, tournament_id, reason) values ('00000000-0000-4000-8000-0000000000b1', 'manual_adjustment', -10, '00000000-0000-4000-8000-0000000000c1', 'Тест: түзету')$$);
select pg_temp.is_true('6и. Рейтинг: 100 − 10 = 90', $$(select points from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1') = 90$$);

-- Мәртебе
select pg_temp.fails('Себепсіз тоқтату (suspended) тоқтатылды', $$update public.guilds set status = 'suspended' where id = '00000000-0000-4000-8000-0000000000b2'$$, '23514');
select pg_temp.ok('Себебімен және мерзімімен тоқтату', $$update public.guilds set status = 'suspended', suspended_reason = 'Тест', suspended_until = now() + interval '7 days' where id = '00000000-0000-4000-8000-0000000000b2'$$);
select pg_temp.fails('Белсенді гильдияда тоқтату себебі қалмайды', $$update public.guilds set status = 'active' where id = '00000000-0000-4000-8000-0000000000b2'$$, '23514');

select pg_temp.ok_now('Тоқтатылған гильдияның басшысы кете алады', $$update public.guild_members set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b2' and role = 'leader' and left_at is null$$);

-- 7. Рұқсатсыз кіру
select pg_temp.is_true('7. Тест anon/authenticated рөлдеріне ауыса алады', $$pg_has_role('anon', 'MEMBER') and pg_has_role('authenticated', 'MEMBER')$$);
select pg_temp.denied('7а. anon гильдияларды оқи алмайды', 'anon', $$select count(*) from public.guilds$$);
select pg_temp.denied('7б. authenticated аккаунттарды оқи алмайды', 'authenticated', $$select count(*) from public.accounts$$);
select pg_temp.denied('7в. anon гильдия қоса алмайды', 'anon', $$insert into public.guilds (slug, name, game) values ('x-hack', 'Hack', 'X')$$);
select pg_temp.denied('7г. anon рейтингті оқи алмайды', 'anon', $$select count(*) from public.guild_ratings$$);
select pg_temp.denied('7д. authenticated тарихты оқи алмайды', 'authenticated', $$select count(*) from public.audit_log$$);
select pg_temp.denied('7е. anon басшылықты ауыстыра алмайды', 'anon', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000a2', 'owner', 'hack')$$);
select pg_temp.denied('7ж. authenticated құрамды өзгерте алмайды', 'authenticated', $$delete from public.tournament_roster$$);
select pg_temp.is_true('7з. 13 жаңа кестенің бәрінде RLS қосулы', $$(select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity and c.relname in ('accounts', 'guilds', 'guild_alliance_memberships',
  'guild_members', 'guild_applications', 'tournaments', 'tournament_registrations', 'tournament_roster', 'tournament_results',
  'rating_events', 'news', 'complaints', 'audit_log')) = 13$$);
select pg_temp.is_true('7и. claim_daily_cosmetic search_path бекітілді', $$exists (select 1 from pg_proc where proname = 'claim_daily_cosmetic' and array_to_string(proconfig, ',') like '%search_path=%')$$);

-- 8. Сервердің (service_role) құқықтары — нәтижесі кері қайтарылады
select pg_temp.is_true('8. Тест service_role рөліне ауыса алады', $$pg_has_role('service_role', 'MEMBER')$$);
select pg_temp.as_role('8а. service_role аккаунттарды оқиды', 'service_role', $$select count(*) from public.accounts$$);
select pg_temp.as_role_steps('8б. service_role гильдия мен басшыны бір транзакцияда қосады (commit тексерісі өтеді)', 'service_role', array[
  $$insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-0000000000b9', 'test-g9', 'Test G9', 'Free Fire')$$,
  $$insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-0000000000b9')$$,
  $$insert into public.guild_members (guild_id, account_id, role) values ('00000000-0000-4000-8000-0000000000b9', '00000000-0000-4000-8000-0000000000a5', 'leader')$$]);
select pg_temp.as_role_steps('8б2. service_role басшысыз белсенді гильдия құра алмайды', 'service_role', array[
  $$insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-0000000000b8', 'test-g8', 'Test G8', 'Free Fire')$$], 'P0001');
select pg_temp.as_role('8в. service_role мүшені өзгертеді', 'service_role', $$update public.guild_members set role = 'deputy' where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a4'$$);
select pg_temp.as_role('8г. service_role рейтингке жазады', 'service_role', $$insert into public.rating_events (guild_id, kind, points, reason) values ('00000000-0000-4000-8000-0000000000b1', 'manual_adjustment', 5, 'Тест: service_role')$$);
select pg_temp.as_role('8д. service_role тарихқа жазады', 'service_role', $$insert into public.audit_log (actor_kind, action, entity_type) values ('system', 'test.service_role', 'test')$$);
select pg_temp.as_role('8е. service_role басшылықты ауыстырады', 'service_role', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000a2', 'owner', 'Тест: service_role')$$);
select pg_temp.as_role('8ж. service_role рейтинг көрінісін оқиды', 'service_role', $$select count(*) from public.guild_ratings$$);
select pg_temp.as_role_steps('8з. service_role журналды өзгерте алмайды', 'service_role', array[$$update public.audit_log set action = 'x'$$], '42501');
select pg_temp.as_role_steps('8и. service_role журналды өшіре алмайды', 'service_role', array[$$delete from public.rating_events$$], '42501');

-- 9. claim_daily_cosmetic search_path өзгергеннен кейін (сынақ telegram_id; кері қайтарылады)
select pg_temp.is_true('9. Сынақ ID-і (теріс сан) нақты аккаунттардың ешқайсысында жоқ', $$not exists (select 1 from public.users where telegram_id = -990000000099)
  and not exists (select 1 from public.cosmetic_tokens where telegram_id = -990000000099)$$);
select pg_temp.ok('9. Сынақ пайдаланушысы', $$insert into public.users (telegram_id, username, display_name, tokens) values (-990000000099, '@a782_test', 'A782 Test', 0)$$);
select pg_temp.is_true('9а. Бірінші алу: +5', $$(select claimed and balance = 5 from public.claim_daily_cosmetic(-990000000099))$$);
select pg_temp.is_true('9б. Сол күні екінші рет берілмейді', $$(select not claimed and balance = 5 from public.claim_daily_cosmetic(-990000000099))$$);
select pg_temp.as_role('9в. Сервер (service_role) шақыра алады', 'service_role', $$select * from public.claim_daily_cosmetic(-990000000099)$$);
select pg_temp.denied('9г. anon шақыра алмайды', 'anon', $$select * from public.claim_daily_cosmetic(-990000000099)$$);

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
