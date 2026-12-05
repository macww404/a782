-- A782 DIGITAL — 4-кезең: басқару рөлдері, басшы құқықтары, матч кестесі (тор), нәтиже дәлелі, хабарландыру кезегі.
-- Рөлдер өзгермейді: Owner, Guild Leader, Guild Deputy, Member (1-кезең). Бөлек турнир әкімшісі жоқ.
-- Бар функциялар қайта жазылмайды: тек басшы құқығын тексеретін бір жол қосылады (генератормен, түпнұсқадан).
-- Құқық әр шақыруда дерекқордан тексеріледі: басшы ауысса, ескі сессиямен де басқару бірден тоқтайды.
begin;

do $$
begin
  if to_regclass('public.tournament_matches') is null then
    raise exception '3-кезең қолданылмаған (tournament_matches жоқ)';
  end if;
  if to_regclass('public.guild_leader_permissions') is not null then
    raise exception '4-кезең бұрын қолданылған';
  end if;
end $$;

-- ---------- 1. Басшы құқықтары (Owner жеке қосады/өшіреді) ----------
create function public.a782_perm_keys()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['edit_logo', 'edit_banner', 'edit_description', 'edit_color', 'members', 'applications',
               'deputy', 'tournaments', 'withdraw', 'match_reports', 'reschedule']::text[]
$$;

create table public.guild_leader_permissions (
  guild_id    uuid not null references public.guilds (id) on delete cascade,
  account_id  uuid not null references public.accounts (id) on delete cascade,
  perms       text[] not null default '{}',
  updated_by  uuid references public.accounts (id) on delete set null,
  updated_at  timestamptz not null default now(),
  primary key (guild_id, account_id),
  check (perms <@ array['edit_logo', 'edit_banner', 'edit_description', 'edit_color', 'members', 'applications',
                        'deputy', 'tournaments', 'withdraw', 'match_reports', 'reschedule']::text[])
);

-- Жазба жоқ болса — барлық құқық (бұрынғы мінез-құлық сақталады). Басшы болмаса — ешқандай құқық жоқ.
create function public.a782_leader_can(p_guild uuid, p_actor uuid, p_perm text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from public.guild_members m join public.accounts a on a.id = m.account_id
                  where m.guild_id = p_guild and m.account_id = p_actor and m.role = 'leader' and m.left_at is null and a.status = 'active')
     and coalesce((select p_perm = any (lp.perms) from public.guild_leader_permissions lp where lp.guild_id = p_guild and lp.account_id = p_actor), true)
$$;

create function public.a782_require_perm(p_guild uuid, p_actor uuid, p_actor_kind text, p_perm text)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_perm is null or not (p_perm = any (public.a782_perm_keys())) then
    raise exception 'Құқық атауы дұрыс емес' using errcode = '22023';
  end if;
  if p_actor_kind = 'owner' then return; end if;
  if p_actor_kind <> 'guild_leader' or not public.a782_leader_can(p_guild, p_actor, p_perm) then
    raise exception 'Рұқсат жоқ: Owner бұл құқықты бермеген (%)', p_perm using errcode = '42501';
  end if;
end;
$$;

-- Басшы ауысқанда Owner шектеуі жаңа басшыға көшеді (шектеу гильдия басшылығына тиесілі; Owner кез келген уақытта өзгертеді)
create function public.a782_leader_perms_reset()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_src uuid;
begin
  -- Шектеу адамға емес, гильдия басшылығына тиесілі: басшылық ауысқанда жаңа басшыға көшеді
  -- (балама аккаунтқа беру арқылы Owner шектеуін айналып өтуге болмайды). Owner кейін өзгерте алады.
  -- Ескі басшының жазбасы оның басшы емес кезінде ешқандай құқық бермейді (a782_leader_can басшы рөлін тексереді).
  if new.role = 'leader' and new.left_at is null and (old.role <> 'leader' or old.left_at is not null) then
    select account_id into v_src from public.guild_leader_permissions
     where guild_id = new.guild_id order by updated_at desc, account_id limit 1;
    if v_src is not null then
      delete from public.guild_leader_permissions where guild_id = new.guild_id and account_id <> v_src;
      update public.guild_leader_permissions set account_id = new.account_id where guild_id = new.guild_id and account_id = v_src;
    end if;
  end if;
  return new;
end;
$$;
create trigger guild_members_leader_perms_reset after update of role, left_at on public.guild_members
  for each row execute function public.a782_leader_perms_reset();

create function public.a782_leader_permissions(p_guild uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'leader', (select m.account_id from public.guild_members m where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null),
    'custom', exists (select 1 from public.guild_leader_permissions lp join public.guild_members m on m.guild_id = lp.guild_id and m.account_id = lp.account_id
                       where lp.guild_id = p_guild and m.role = 'leader' and m.left_at is null),
    'perms', coalesce((select to_jsonb(lp.perms) from public.guild_leader_permissions lp join public.guild_members m on m.guild_id = lp.guild_id and m.account_id = lp.account_id
                        where lp.guild_id = p_guild and m.role = 'leader' and m.left_at is null), to_jsonb(public.a782_perm_keys())),
    'all', to_jsonb(public.a782_perm_keys()))
$$;

create function public.a782_admin_set_leader_perms(p_actor uuid, p_guild uuid, p_perms text[])
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_leader uuid;
  v_old text[];
begin
  if p_perms is null or not (p_perms <@ public.a782_perm_keys()) then
    raise exception 'Белгісіз құқық' using errcode = '22023';
  end if;
  perform 1 from public.guilds where id = p_guild for update;
  if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
  select account_id into v_leader from public.guild_members where guild_id = p_guild and role = 'leader' and left_at is null;
  if v_leader is null then raise exception 'Гильдияның басшысы жоқ' using errcode = 'P0001'; end if;
  select perms into v_old from public.guild_leader_permissions where guild_id = p_guild and account_id = v_leader;
  insert into public.guild_leader_permissions (guild_id, account_id, perms, updated_by, updated_at)
  values (p_guild, v_leader, (select coalesce(array_agg(distinct x order by x), '{}') from unnest(p_perms) x), p_actor, now())
  on conflict (guild_id, account_id) do update set perms = excluded.perms, updated_by = excluded.updated_by, updated_at = now();
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'guild.leader_permissions', 'guild', p_guild::text,
          jsonb_build_object('leader', v_leader, 'from', coalesce(to_jsonb(v_old), '"all"'::jsonb), 'to', to_jsonb(p_perms)));
end;
$$;

-- Owner: расталған (Telegram байланысқан, белсенді) аккаунтты басшы етеді және құқықтарын бірге сақтайды.
-- Username тек іздеу үшін; мұнда тек тұрақты account_id (оның telegram_id-і міндетті).
create function public.a782_admin_assign_leader(p_actor uuid, p_guild uuid, p_account uuid, p_perms text[], p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_perms is null or not (p_perms <@ public.a782_perm_keys()) then
    raise exception 'Белгісіз құқық' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Себеп керек' using errcode = '22023'; end if;
  perform 1 from public.guilds g where g.id = p_guild for update;
  if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
  if exists (select 1 from public.guilds g where g.id = p_guild and g.status = 'archived') then
    raise exception 'Гильдия архивте' using errcode = 'P0001';
  end if;
  perform 1 from public.accounts a where a.id = p_account and a.status = 'active' and a.telegram_id is not null for share;
  if not found then
    raise exception 'Аккаунт расталмаған: адам алдымен ботта /login арқылы сайтқа кіруі керек' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.guild_members m where m.guild_id = p_guild and m.account_id = p_account and m.left_at is null) then
    insert into public.guild_members (guild_id, account_id, role) values (p_guild, p_account, 'member');
  end if;
  if not exists (select 1 from public.guild_members m where m.guild_id = p_guild and m.account_id = p_account and m.role = 'leader' and m.left_at is null) then
    perform public.a782_transfer_guild_leadership(p_guild, p_account, p_actor, 'owner', p_reason);
  end if;
  perform public.a782_admin_set_leader_perms(p_actor, p_guild, p_perms);
  perform public.a782_notify_leader(p_guild, 'leader.assigned', jsonb_build_object('perms', to_jsonb(p_perms)));
end;
$$;

-- Owner: аккаунтты тұрақты Telegram ID бойынша табу (бот username-ді өзі ID-ге айналдырады)
create function public.a782_admin_account_by_telegram(p_telegram_id bigint)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', a.id, 'display_name', a.display_name, 'status', a.status,
           'guilds', coalesce((select jsonb_agg(jsonb_build_object('guild', g.name, 'slug', g.slug, 'game', g.game, 'role', m.role) order by g.game)
                                 from public.guild_members m join public.guilds g on g.id = m.guild_id where m.account_id = a.id and m.left_at is null), '[]'::jsonb))
    from public.accounts a where a.telegram_id = p_telegram_id
$$;

-- Owner: соңғы әрекеттер тарихы (гильдия / турнир / құқық)
create function public.a782_admin_audit_recent(p_limit integer, p_guild uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(x order by x->>'at' desc), '[]'::jsonb) from (
    select jsonb_build_object('at', l.created_at, 'kind', l.actor_kind, 'action', l.action, 'entity', l.entity_type, 'id', l.entity_id,
             'actor', (select a.display_name from public.accounts a where a.id = l.actor_account_id), 'details', l.details) x
      from public.audit_log l
     where (l.entity_type in ('guild', 'tournament', 'rating_formula', 'fixture') or l.action like 'guild.%')
       and (p_guild is null or l.entity_id = p_guild::text)
     order by l.created_at desc, l.id desc
     limit least(greatest(coalesce(p_limit, 20), 1), 50)) s
$$;

-- ---------- 2. Хабарландыру кезегі (бот жібереді; сайт пен бот бір дерекқорда) ----------
create table public.a782_notifications (
  id           bigint generated always as identity primary key,
  account_id   uuid not null references public.accounts (id) on delete cascade,
  telegram_id  bigint not null,
  kind         text not null check (kind in ('fixture.new', 'fixture.time', 'fixture.soon', 'fixture.result', 'leader.assigned', 'leader.permissions',
                                             'fixture.disputed', 'fixture.review', 'guild.sanction')),
  payload      jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now(),
  next_at      timestamptz not null default now(),
  attempts     integer not null default 0,
  sent_at      timestamptz,
  state        text not null default 'pending' check (state in ('pending', 'sent', 'failed')),
  last_error   text
);
create index a782_notifications_due_idx on public.a782_notifications (next_at) where state = 'pending';

-- Гильдияның қазіргі басшысына (Telegram байланысқан болса) хабар
create function public.a782_notify_leader(p_guild uuid, p_kind text, p_payload jsonb)
returns void
language sql
set search_path = ''
as $$
  insert into public.a782_notifications (account_id, telegram_id, kind, payload)
  select a.id, a.telegram_id, p_kind, coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('guild', g.name)
    from public.guild_members m join public.accounts a on a.id = m.account_id join public.guilds g on g.id = m.guild_id
   where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null and a.status = 'active' and a.telegram_id is not null
$$;

create function public.a782_notifications_claim(p_limit integer)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare v jsonb;
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then raise exception 'Шек 1–100' using errcode = '22023'; end if;
  update public.a782_notifications set state = 'failed', last_error = coalesce(last_error, 'lease expired')
   where state = 'pending' and attempts >= 5 and next_at <= now();
  update public.a782_notifications n set state = 'failed', last_error = 'not_leader'
   where n.state = 'pending' and n.next_at <= now()
     and not exists (select 1 from public.guild_members m join public.guilds g on g.id = m.guild_id join public.accounts a on a.id = m.account_id
                      where m.account_id = n.account_id and m.role = 'leader' and m.left_at is null and a.status = 'active' and a.telegram_id = n.telegram_id
                        and (n.payload->>'guild' is null or g.name = n.payload->>'guild'));
  with due as (
    select id from public.a782_notifications where state = 'pending' and next_at <= now()
     order by next_at limit p_limit for update skip locked
  ), upd as (
    update public.a782_notifications n set attempts = n.attempts + 1, next_at = now() + interval '5 minutes'
      from due where n.id = due.id
    returning n.id, n.telegram_id, n.kind, n.payload, n.attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'telegram_id', telegram_id, 'kind', kind, 'payload', payload, 'attempt', attempts) order by id), '[]'::jsonb) into v from upd;
  return v;
end;
$$;

create function public.a782_notifications_result(p_id bigint, p_attempt integer, p_ok boolean, p_error text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_id is null or p_ok is null or p_attempt is null then raise exception 'Дерек жетіспейді' using errcode = '22023'; end if;
  -- Тек осы талпыныстың иесі нәтиже жаза алады (ескі жұмысшы жаңа талпынысты өзгертпейді)
  update public.a782_notifications
     set state = case when p_ok then 'sent' when attempts >= 5 then 'failed' else 'pending' end,
         sent_at = case when p_ok then now() end,
         last_error = case when p_ok then null else left(coalesce(p_error, 'unknown'), 300) end,
         next_at = case when p_ok then next_at else now() + make_interval(mins => power(2, least(attempts, 6))::int) end
   where id = p_id and attempts = p_attempt and state = 'pending';
end;
$$;

-- ---------- 3. Матч кестесі (турнир торы), нәтиже есебі мен дәлел, уақыт өзгерту өтінімі ----------
create table public.tournament_fixtures (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null,
  game           text not null,
  round          text not null default '' check (length(round) <= 60),
  guild_a        uuid not null,
  guild_b        uuid not null,
  scheduled_at   timestamptz,
  status         text not null default 'scheduled' check (status in ('scheduled', 'confirmed', 'cancelled')),
  match_id       uuid unique references public.tournament_matches (id) on delete restrict,
  reminded_at    timestamptz,
  created_by     uuid references public.accounts (id) on delete set null,
  created_at     timestamptz not null default now(),
  bracket_round  smallint check (bracket_round between 1 and 6),
  bracket_slot   smallint check (bracket_slot between 0 and 31),
  -- Екі басшы есебінің күйі: open (есеп жоқ/біреу), awaiting_owner (сәйкес), disputed (сәйкес емес), evidence_requested (Owner қосымша дәлел сұрады)
  review         text not null default 'open' check (review in ('open', 'awaiting_owner', 'disputed', 'evidence_requested')),
  review_note    text not null default '' check (length(review_note) <= 500),
  require_video  boolean not null default false,  -- финал сияқты маңызды матчта видео/стрим жазбасы міндетті
  owner_alert    boolean not null default false,  -- Owner-ге Telegram хабары кезекте (дау не жаңа дәлел)
  check (guild_a <> guild_b),
  check ((status = 'confirmed') = (match_id is not null)),
  check ((bracket_round is null) = (bracket_slot is null)),
  check (bracket_slot < 32 >> (bracket_round - 1)),
  foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  foreign key (guild_a, game) references public.guilds (id, game) on update cascade on delete restrict,
  foreign key (guild_b, game) references public.guilds (id, game) on update cascade on delete restrict
);
create index tournament_fixtures_t_idx on public.tournament_fixtures (tournament_id, scheduled_at);
create unique index tournament_fixtures_bracket_key on public.tournament_fixtures (tournament_id, bracket_round, bracket_slot)
  where bracket_round is not null and status <> 'cancelled';

-- Плей-офф торы (Single Elimination): турнирге біреу, өлшемі 4/8/16/32/64
create table public.tournament_brackets (
  tournament_id  uuid primary key references public.tournaments (id) on delete restrict,
  size           smallint not null check (size in (4, 8, 16, 32, 64)),
  created_by     uuid references public.accounts (id) on delete set null,
  created_at     timestamptz not null default now()
);

create table public.fixture_reports (
  id            uuid primary key default gen_random_uuid(),
  fixture_id    uuid not null references public.tournament_fixtures (id) on delete cascade,
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  score_a       integer not null check (score_a between 0 and 999),
  score_b       integer not null check (score_b between 0 and 999),
  proof_url     text not null check (length(proof_url) between 12 and 500 and proof_url ~ '^https://[^\s<>"'']+$'),
  proof_kind    text not null default 'screenshot' check (proof_kind in ('screenshot', 'video', 'stream')),
  note          text not null default '' check (length(note) <= 500),
  status        text not null default 'pending' check (status in ('pending', 'accepted', 'rejected')),
  submitted_by  uuid not null references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now(),
  decided_at    timestamptz,
  decided_by    uuid references public.accounts (id) on delete set null
);
create unique index fixture_reports_one_pending on public.fixture_reports (fixture_id, guild_id) where status = 'pending';

-- Қосымша дәлел (Owner сұрағанда не басшы өзі қосады). Тек қосылады: өзгерту/өшіру жоқ.
create table public.fixture_evidence (
  id            uuid primary key default gen_random_uuid(),
  fixture_id    uuid not null references public.tournament_fixtures (id) on delete restrict,
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  url           text not null check (length(url) between 12 and 500 and url ~ '^https://[^\s<>"'']+$'),
  kind          text not null check (kind in ('screenshot', 'video', 'stream')),
  note          text not null default '' check (length(note) <= 500),
  submitted_by  uuid not null references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now()
);
create index fixture_evidence_fx_idx on public.fixture_evidence (fixture_id, created_at);

-- Owner жазасы: ескерту не турнирден шеттету. Тек қосылады.
create table public.guild_sanctions (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null references public.tournaments (id) on delete restrict,
  guild_id       uuid not null references public.guilds (id) on delete restrict,
  fixture_id     uuid references public.tournament_fixtures (id) on delete restrict,
  kind           text not null check (kind in ('warning', 'disqualify')),
  reason         text not null check (length(btrim(reason)) between 5 and 500),
  created_by     uuid references public.accounts (id) on delete set null,
  created_at     timestamptz not null default now()
);
create index guild_sanctions_t_idx on public.guild_sanctions (tournament_id, guild_id);
create unique index guild_sanctions_one_dq on public.guild_sanctions (tournament_id, guild_id) where kind = 'disqualify';

-- Есеп пен дәлел жасырын өзгертілмейді және өшірілмейді (тек есеп күйін Owner шешімі өзгертеді)
create function public.a782_integrity_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Есеп, дәлел және шешім өшірілмейді (%)', tg_table_name using errcode = '42501';
  end if;
  if tg_table_name <> 'fixture_reports' then
    raise exception 'Есеп, дәлел және шешім өзгертілмейді (%)', tg_table_name using errcode = '42501';
  end if;
  if (new.fixture_id, new.guild_id, new.score_a, new.score_b, new.proof_url, new.proof_kind, new.note, new.submitted_by, new.created_at)
         is not distinct from (old.fixture_id, old.guild_id, old.score_a, old.score_b, old.proof_url, old.proof_kind, old.note, old.submitted_by, old.created_at) then
    return new;
  end if;
  raise exception 'Есеп, дәлел және шешім өзгертілмейді (%)', tg_table_name using errcode = '42501';
end;
$$;
create trigger fixture_reports_immutable before update or delete on public.fixture_reports for each row execute function public.a782_integrity_guard();
create trigger fixture_evidence_immutable before update or delete on public.fixture_evidence for each row execute function public.a782_integrity_guard();
create trigger guild_sanctions_immutable before update or delete on public.guild_sanctions for each row execute function public.a782_integrity_guard();

create table public.fixture_time_requests (
  id            uuid primary key default gen_random_uuid(),
  fixture_id    uuid not null references public.tournament_fixtures (id) on delete cascade,
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  proposed_at   timestamptz not null,
  reason        text not null check (length(btrim(reason)) between 3 and 300),
  status        text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'closed')),
  requested_by  uuid not null references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now(),
  decided_at    timestamptz,
  decided_by    uuid references public.accounts (id) on delete set null
);
create unique index fixture_time_requests_one_pending on public.fixture_time_requests (fixture_id, guild_id) where status = 'pending';

-- Owner: торға матч қосу (екі гильдия да осы турнирге қабылданған, бір ойын). Екі басшыға «жаңа қарсылас».
create function public.a782_admin_create_fixture(p_actor uuid, p_tournament uuid, p_guild_a uuid, p_guild_b uuid, p_round text, p_at timestamptz)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_id uuid;
begin
  if p_guild_a is null or p_guild_b is null or p_guild_a = p_guild_b then raise exception 'Екі түрлі гильдия керек' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Матчты тек жүріп жатқан турнирде құруға болады' using errcode = 'P0001'; end if;
  if (select count(*) from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved' and r.guild_id in (p_guild_a, p_guild_b)) <> 2 then
    raise exception 'Екі гильдия да осы турнирге қабылданған болуы керек' using errcode = '23514';
  end if;
  insert into public.tournament_fixtures (tournament_id, game, round, guild_a, guild_b, scheduled_at, created_by)
  values (p_tournament, t.game, left(btrim(coalesce(p_round, '')), 60), p_guild_a, p_guild_b, p_at, p_actor) returning id into v_id;
  perform public.a782_notify_leader(p_guild_a, 'fixture.new', jsonb_build_object('tournament', t.title, 'opponent', (select name from public.guilds where id = p_guild_b), 'at', p_at, 'round', p_round));
  perform public.a782_notify_leader(p_guild_b, 'fixture.new', jsonb_build_object('tournament', t.title, 'opponent', (select name from public.guilds where id = p_guild_a), 'at', p_at, 'round', p_round));
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture', 'tournament', p_tournament::text, jsonb_build_object('fixture', v_id, 'a', p_guild_a, 'b', p_guild_b, 'at', p_at));
  return v_id;
end;
$$;

-- Раунд атауы: соңынан санағанда Финал, 1/2, 1/4 ...
create function public.a782_bracket_round_name(p_size integer, p_round integer)
returns text
language sql
immutable
set search_path = ''
as $$
  select case (p_size >> p_round) when 1 then 'Финал' when 2 then '1/2 финал' when 4 then '1/4 финал' else '1/' || (p_size >> p_round) || ' финал' end
$$;

-- Owner: плей-офф торын құру. Гильдиялар реті — жұптар (1–2, 3–4, ...). Тек жүріп жатқан турнирде, бір рет.
create function public.a782_admin_create_bracket(p_actor uuid, p_tournament uuid, p_guilds uuid[], p_first_at timestamptz, p_gap_minutes integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  n int := coalesce(cardinality(p_guilds), 0);
  i int;
  v_id uuid;
begin
  if n not in (4, 8, 16, 32, 64) then raise exception 'Тор өлшемі 4, 8, 16, 32 не 64 гильдия болуы керек' using errcode = '22023'; end if;
  if (select count(distinct g) from unnest(p_guilds) g where g is not null) <> n then raise exception 'Гильдиялар қайталанбауы керек' using errcode = '22023'; end if;
  if p_gap_minutes is null or p_gap_minutes not between 0 and 10080 then raise exception 'Аралық 0–10080 минут' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Торды турнир басталғанда ғана құруға болады' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_brackets where tournament_id = p_tournament) then raise exception 'Бұл турнирде тор бар' using errcode = '23505'; end if;
  if (select count(*) from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved' and r.guild_id = any (p_guilds)) <> n then
    raise exception 'Барлық гильдия осы турнирге қабылданған болуы керек' using errcode = '23514';
  end if;
  insert into public.tournament_brackets (tournament_id, size, created_by) values (p_tournament, n, p_actor);
  for i in 0 .. n / 2 - 1 loop
    v_id := public.a782_admin_create_fixture(p_actor, p_tournament, p_guilds[2 * i + 1], p_guilds[2 * i + 2], public.a782_bracket_round_name(n, 1),
                                             p_first_at + make_interval(mins => p_gap_minutes * i));
    update public.tournament_fixtures set bracket_round = 1, bracket_slot = i where id = v_id;
  end loop;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.bracket', 'tournament', p_tournament::text, jsonb_build_object('size', n, 'guilds', to_jsonb(p_guilds)));
  return n;
end;
$$;

-- Owner: матч уақытын өзгерту (екі басшыға хабар; күтіп тұрған уақыт өтінімдері жабылады)
create function public.a782_admin_reschedule_fixture(p_actor uuid, p_fixture uuid, p_at timestamptz)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_title text;
  v_status text;
begin
  if p_at is null then raise exception 'Уақыт керек' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select title, status into v_title, v_status from public.tournaments where id = f.tournament_id for update;
  if v_status <> 'ongoing' then raise exception 'Уақытты тек жүріп жатқан турнирде өзгертуге болады' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Тек жоспарланған матчтың уақыты өзгереді' using errcode = 'P0001'; end if;
  update public.tournament_fixtures set scheduled_at = p_at, reminded_at = null where id = p_fixture;
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  perform public.a782_notify_leader(g, 'fixture.time', jsonb_build_object('tournament', v_title, 'from', f.scheduled_at, 'at', p_at, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_time', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'from', f.scheduled_at, 'to', p_at));
end;
$$;

-- Ішкі: екі басшының күтудегі есебіне қарай review күйі. Owner қосымша дәлел сұраған болса, шешімге дейін сақталады.
create function public.a782_fixture_review_refresh(p_fixture uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare
  v text;
begin
  update public.tournament_fixtures fx set review = case
      when fx.review = 'evidence_requested' then 'evidence_requested'
      when (select count(distinct r.guild_id) from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending') < 2 then 'open'
      when (select count(distinct (r.score_a, r.score_b)) from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending') = 1 then 'awaiting_owner'
      else 'disputed' end
   where fx.id = p_fixture
  returning fx.review into v;
  return v;
end;
$$;

-- Басшы: өз гильдиясының матч нәтижесі + дәлел (скриншот/видео сілтемесі). Түпкілікті растау — тек Owner.
create function public.a782_submit_fixture_report(p_actor uuid, p_actor_kind text, p_fixture uuid, p_guild uuid, p_score_a integer, p_score_b integer, p_proof_url text, p_note text,
                                                  p_proof_kind text default 'screenshot')
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_id uuid;
  v_review text;
begin
  if p_actor_kind <> 'guild_leader' then raise exception 'Есепті тек гильдия басшысы жібереді' using errcode = '42501'; end if;
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'match_reports');
  select fx.*, t.status as t_status into f from public.tournament_fixtures fx join public.tournaments t on t.id = fx.tournament_id where fx.id = p_fixture for update of fx for share of t;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  if p_guild not in (f.guild_a, f.guild_b) then raise exception 'Бұл матч сіздің гильдияңыздікі емес' using errcode = '42501'; end if;
  if f.status <> 'scheduled' or f.t_status <> 'ongoing' then raise exception 'Нәтиже тек жүріп жатқан турнирдің жоспарланған матчына жіберіледі' using errcode = 'P0001'; end if;
  if p_score_a is null or p_score_b is null or p_score_a not between 0 and 999 or p_score_b not between 0 and 999 then raise exception 'Есеп 0–999' using errcode = '22023'; end if;
  if p_proof_url is null or length(p_proof_url) not between 12 and 500 or p_proof_url !~ '^https://[^\s<>"'']+$' then raise exception 'Дәлел сілтемесі https:// болуы керек' using errcode = '22023'; end if;
  if coalesce(p_proof_kind, '') not in ('screenshot', 'video', 'stream') then raise exception 'Дәлел түрі: скриншот, видео не стрим' using errcode = '22023'; end if;
  if f.require_video and p_proof_kind = 'screenshot' then
    raise exception 'Бұл матчқа толық экран видеосы не стрим жазбасы міндетті' using errcode = '22023';
  end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = f.tournament_id and r.guild_id = p_guild and r.status = 'approved') then
    raise exception 'Гильдия бұл турнирден шеттетілген' using errcode = '42501';
  end if;
  if exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and r.submitted_by = p_actor and r.guild_id <> p_guild) then
    raise exception 'Бір адам матчқа екі тараптан есеп жібере алмайды' using errcode = '42501';
  end if;
  insert into public.fixture_reports (fixture_id, guild_id, score_a, score_b, proof_url, proof_kind, note, submitted_by)
  values (p_fixture, p_guild, p_score_a, p_score_b, p_proof_url, p_proof_kind, left(coalesce(p_note, ''), 500), p_actor) returning id into v_id;
  v_review := public.a782_fixture_review_refresh(p_fixture);
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'fixture.report', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'guild', p_guild, 'score', p_score_a || ':' || p_score_b, 'proof_kind', p_proof_kind, 'review', v_review));
  if v_review = 'disputed' and f.review <> 'disputed' then
    update public.tournament_fixtures set owner_alert = true where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.disputed', jsonb_build_object('tournament', (select title from public.tournaments where id = f.tournament_id), 'round', f.round))
       from unnest(array[f.guild_a, f.guild_b]) g;
  end if;
  return v_id;
end;
$$;

-- Басшы: матч уақытын өзгертуге өтінім (Owner шешеді)
create function public.a782_request_fixture_time(p_actor uuid, p_actor_kind text, p_fixture uuid, p_guild uuid, p_at timestamptz, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_id uuid;
begin
  if p_actor_kind <> 'guild_leader' then raise exception 'Өтінімді тек гильдия басшысы жібереді' using errcode = '42501'; end if;
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'reschedule');
  -- Құлыптау реті барлық жерде бірдей: турнир → матч → өтінім
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  if (select status from public.tournaments where id = f.tournament_id for update) <> 'ongoing' then
    raise exception 'Өтінім тек жүріп жатқан турнирде жіберіледі' using errcode = 'P0001';
  end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if p_guild not in (f.guild_a, f.guild_b) then raise exception 'Бұл матч сіздің гильдияңыздікі емес' using errcode = '42501'; end if;
  if f.status <> 'scheduled' then raise exception 'Тек жоспарланған матч' using errcode = 'P0001'; end if;
  if p_at is null or p_at <= now() then raise exception 'Болашақ уақыт керек' using errcode = '22023'; end if;
  insert into public.fixture_time_requests (fixture_id, guild_id, proposed_at, reason, requested_by)
  values (p_fixture, p_guild, p_at, btrim(coalesce(p_reason, '')), p_actor) returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'fixture.time_request', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'guild', p_guild, 'at', p_at));
  return v_id;
end;
$$;

create function public.a782_admin_decide_time_request(p_actor uuid, p_request uuid, p_approve boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
begin
  select * into r from public.fixture_time_requests where id = p_request;
  if not found then raise exception 'Өтінім табылмады не қаралған' using errcode = 'P0002'; end if;
  -- Құлыптау реті: турнир → матч → өтінім (қатар шешім/түзетумен тығырық болмайды), сосын күйі қайта тексеріледі
  perform 1 from public.tournaments where id = (select tournament_id from public.tournament_fixtures where id = r.fixture_id) for update;
  perform 1 from public.tournament_fixtures where id = r.fixture_id for update;
  select * into r from public.fixture_time_requests where id = p_request for update;
  if r.status <> 'pending' then raise exception 'Өтінім табылмады не қаралған' using errcode = 'P0002'; end if;
  if p_approve then
    perform public.a782_admin_reschedule_fixture(p_actor, r.fixture_id, r.proposed_at); -- басқа өтінімдер 'closed'
    update public.fixture_time_requests set status = 'approved', decided_at = now(), decided_by = p_actor where id = p_request;
  else
    update public.fixture_time_requests set status = 'rejected', decided_at = now(), decided_by = p_actor where id = p_request and status = 'pending';
    insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
    values (p_actor, 'owner', 'fixture.time_rejected', 'fixture', r.fixture_id::text, jsonb_build_object('request', p_request));
  end if;
end;
$$;

-- Owner: түпкілікті нәтиже. 3-кезеңнің a782_admin_record_match қайта қолданылады (статистика сол кестеден).
create function public.a782_admin_confirm_fixture(p_actor uuid, p_fixture uuid, p_score_a integer, p_score_b integer)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_match uuid;
  v_title text;
  v_size int;
  v_win uuid;
  v_other uuid;
  v_next uuid;
begin
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select title into v_title from public.tournaments where id = f.tournament_id for update;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Матч бұрын расталған не болдырылмаған' using errcode = 'P0001'; end if;
  if f.bracket_round is not null and p_score_a is not distinct from p_score_b then raise exception 'Плей-офф матчында тең нәтиже болмайды' using errcode = '22023'; end if;
  -- Даулы не дәлел күтіп тұрған матч тікелей расталмайды: тек Owner шешімі (себебімен) арқылы
  if f.review in ('disputed', 'evidence_requested') and coalesce(current_setting('a782.resolving', true), '') <> 'on' then
    raise exception 'Матч даулы: нәтижені тек себебін жазып, шешім арқылы бекітуге болады' using errcode = 'P0001';
  end if;
  if f.review = 'awaiting_owner' and coalesce(current_setting('a782.resolving', true), '') <> 'on'
     and exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and (r.score_a, r.score_b) <> (p_score_a, p_score_b)) then
    raise exception 'Есептер басқа нәтижені көрсетеді: өзгеше нәтижені тек себебін жазып, шешім арқылы бекітуге болады' using errcode = 'P0001';
  end if;
  v_match := public.a782_admin_record_match(p_actor, f.tournament_id, f.guild_a, f.guild_b, p_score_a, p_score_b, f.round);
  update public.tournament_fixtures set status = 'confirmed', match_id = v_match where id = p_fixture;
  update public.fixture_reports set status = case when score_a = p_score_a and score_b = p_score_b then 'accepted' else 'rejected' end,
         decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  perform public.a782_notify_leader(g, 'fixture.result', jsonb_build_object('tournament', v_title, 'score', p_score_a || ':' || p_score_b, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  if f.bracket_round is not null then
    select size into v_size from public.tournament_brackets where tournament_id = f.tournament_id;
    if v_size >> f.bracket_round > 1 then
      select case when m.score_a > m.score_b then x.guild_a else x.guild_b end into v_other
        from public.tournament_fixtures x join public.tournament_matches m on m.id = x.match_id
       where x.tournament_id = f.tournament_id and x.bracket_round = f.bracket_round and x.bracket_slot = (f.bracket_slot # 1) and x.status = 'confirmed';
      if v_other is not null then
        v_win := case when p_score_a > p_score_b then f.guild_a else f.guild_b end;
        v_next := public.a782_admin_create_fixture(p_actor, f.tournament_id,
                    case when f.bracket_slot % 2 = 0 then v_win else v_other end, case when f.bracket_slot % 2 = 0 then v_other else v_win end,
                    public.a782_bracket_round_name(v_size, f.bracket_round + 1), null);
        -- Финал (соңғы тур): толық экран видеосы не стрим жазбасы әдепкіде міндетті (Owner өзгерте алады)
        update public.tournament_fixtures set bracket_round = f.bracket_round + 1, bracket_slot = f.bracket_slot / 2,
               require_video = (v_size >> (f.bracket_round + 1)) = 1 where id = v_next;
      end if;
    end if;
  end if;
  return v_match;
end;
$$;

-- Owner: расталған матч нәтижесін түзету. Жаңа матч жазылып, ескісі өшеді (W/D/L өздігінен қайта есептеледі).
-- Плей-оффта жеңімпаз ауысса: келесі тур матчы әлі ойналмаған болса ғана, сондағы орын жаңа жеңімпазға беріледі.
create function public.a782_admin_correct_fixture(p_actor uuid, p_fixture uuid, p_score_a integer, p_score_b integer, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  m record;
  t record;
  v_size int;
  v_old_win uuid;
  v_new_win uuid;
  nx record;
  v_new uuid;
  v_nx uuid;
begin
  if p_reason is null or length(btrim(p_reason)) < 3 then raise exception 'Түзету себебін жазыңыз' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select * into t from public.tournaments where id = f.tournament_id for update;
  if t.status <> 'ongoing' then raise exception 'Нәтижені тек жүріп жатқан турнирде түзетуге болады' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'confirmed' then raise exception 'Тек расталған матч түзетіледі' using errcode = 'P0001'; end if;
  select * into m from public.tournament_matches where id = f.match_id;
  if m.score_a = p_score_a and m.score_b = p_score_b then raise exception 'Нәтиже өзгермеген' using errcode = '22023'; end if;
  if f.bracket_round is not null then
    if p_score_a is not distinct from p_score_b then raise exception 'Плей-офф матчында тең нәтиже болмайды' using errcode = '22023'; end if;
    v_old_win := case when m.score_a > m.score_b then f.guild_a else f.guild_b end;
    v_new_win := case when p_score_a > p_score_b then f.guild_a else f.guild_b end;
    if v_old_win <> v_new_win then
      select size into v_size from public.tournament_brackets where tournament_id = f.tournament_id;
      select * into nx from public.tournament_fixtures
       where tournament_id = f.tournament_id and bracket_round = f.bracket_round + 1 and bracket_slot = f.bracket_slot / 2 and status <> 'cancelled' for update;
      if found then
        if nx.status = 'confirmed' then
          raise exception 'Келесі тур матчы расталған: алдымен соның нәтижесін түзетіңіз' using errcode = 'P0001';
        end if;
        -- Жұп өзгерді: ескі матч болдырылмайды, жаңа ID-мен қайта құрылады (ескі батырма/есеп/еске салу жарамсыз),
        -- екі гильдия да жаңадан хабар алады (a782_admin_create_fixture)
        update public.tournament_fixtures set status = 'cancelled' where id = nx.id;
        update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = nx.id and status = 'pending';
        update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = nx.id and status = 'pending';
        v_nx := public.a782_admin_create_fixture(p_actor, f.tournament_id,
                  case when f.bracket_slot % 2 = 0 then v_new_win else nx.guild_a end, case when f.bracket_slot % 2 = 0 then nx.guild_b else v_new_win end,
                  nx.round, nx.scheduled_at);
        update public.tournament_fixtures set bracket_round = nx.bracket_round, bracket_slot = nx.bracket_slot, require_video = nx.require_video where id = v_nx;
      end if;
    end if;
  end if;
  v_new := public.a782_admin_record_match(p_actor, f.tournament_id, f.guild_a, f.guild_b, p_score_a, p_score_b, f.round);
  update public.tournament_fixtures set match_id = v_new where id = p_fixture;
  delete from public.tournament_matches where id = m.id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_corrected', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'old', m.score_a || ':' || m.score_b, 'new', p_score_a || ':' || p_score_b, 'reason', btrim(p_reason)));
  perform public.a782_notify_leader(g, 'fixture.result', jsonb_build_object('tournament', t.title, 'score', p_score_a || ':' || p_score_b, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  return v_new;
end;
$$;

-- Басшы: қосымша дәлел (Owner сұрағанда не өз бастамасымен). Тек қосылады; бір гильдияға бір матчқа ең көбі 10.
create function public.a782_submit_fixture_evidence(p_actor uuid, p_actor_kind text, p_fixture uuid, p_guild uuid, p_url text, p_kind text, p_note text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_id uuid;
begin
  if p_actor_kind <> 'guild_leader' then raise exception 'Дәлелді тек гильдия басшысы жібереді' using errcode = '42501'; end if;
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'match_reports');
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  if (select status from public.tournaments where id = f.tournament_id for update) <> 'ongoing' then
    raise exception 'Дәлел тек жүріп жатқан турнирде жіберіледі' using errcode = 'P0001';
  end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if p_guild not in (f.guild_a, f.guild_b) then raise exception 'Бұл матч сіздің гильдияңыздікі емес' using errcode = '42501'; end if;
  if f.status <> 'scheduled' then raise exception 'Тек расталмаған матчқа дәлел қосылады' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = f.tournament_id and r.guild_id = p_guild and r.status = 'approved') then
    raise exception 'Гильдия бұл турнирден шеттетілген' using errcode = '42501';
  end if;
  if p_url is null or length(p_url) not between 12 and 500 or p_url !~ '^https://[^\s<>"'']+$' then raise exception 'Дәлел сілтемесі https:// болуы керек' using errcode = '22023'; end if;
  if coalesce(p_kind, '') not in ('screenshot', 'video', 'stream') then raise exception 'Дәлел түрі: скриншот, видео не стрим' using errcode = '22023'; end if;
  if (select count(*) from public.fixture_evidence e where e.fixture_id = p_fixture and e.guild_id = p_guild) >= 10 then
    raise exception 'Бұл матчқа дәлел саны шегіне жетті (10)' using errcode = 'P0001';
  end if;
  insert into public.fixture_evidence (fixture_id, guild_id, url, kind, note, submitted_by)
  values (p_fixture, p_guild, p_url, p_kind, left(btrim(coalesce(p_note, '')), 500), p_actor) returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'fixture.evidence', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'guild', p_guild, 'kind', p_kind, 'evidence', v_id));
  update public.tournament_fixtures set owner_alert = true where id = p_fixture;
  return v_id;
end;
$$;

-- Owner шешімі: approve (нәтижені бекіту), reject (есептерді қабылдамау — басшылар қайта жібереді), request_evidence.
-- Даулы/дәлел күткен матчта және approve-тан басқа шешімде себеп міндетті. Бәрі audit_log-та.
create function public.a782_admin_resolve_fixture(p_actor uuid, p_fixture uuid, p_decision text, p_score_a integer, p_score_b integer, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  t record;
  v_match uuid;
  v_reason text := left(btrim(coalesce(p_reason, '')), 500);
begin
  if coalesce(p_decision, '') not in ('approve', 'reject', 'request_evidence') then raise exception 'Шешім: approve, reject не request_evidence' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select * into t from public.tournaments where id = f.tournament_id for update;
  if t.status <> 'ongoing' then raise exception 'Шешім тек жүріп жатқан турнирде' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Матч бұрын расталған не болдырылмаған' using errcode = 'P0001'; end if;
  if (p_decision <> 'approve' or f.review in ('disputed', 'evidence_requested')
      or exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and (r.score_a, r.score_b) is distinct from (p_score_a, p_score_b)))
     and length(v_reason) < 3 then
    raise exception 'Шешімнің себебін жазыңыз' using errcode = '22023';
  end if;
  if p_decision = 'approve' then
    perform set_config('a782.resolving', 'on', true);
    v_match := public.a782_admin_confirm_fixture(p_actor, p_fixture, p_score_a, p_score_b);
    perform set_config('a782.resolving', '', true);
  elsif p_decision = 'reject' then
    update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
    update public.tournament_fixtures set review = 'open', review_note = v_reason where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.review', jsonb_build_object('tournament', t.title, 'round', f.round, 'decision', 'reject', 'reason', v_reason))
       from unnest(array[f.guild_a, f.guild_b]) g;
  else
    update public.tournament_fixtures set review = 'evidence_requested', review_note = v_reason where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.review', jsonb_build_object('tournament', t.title, 'round', f.round, 'decision', 'request_evidence',
              'reason', v_reason, 'video', f.require_video))
       from unnest(array[f.guild_a, f.guild_b]) g;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'fixture.review', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'decision', p_decision, 'review_before', f.review, 'reason', v_reason,
                             'score', case when p_decision = 'approve' then p_score_a || ':' || p_score_b end,
                             'reports', (select coalesce(jsonb_agg(jsonb_build_object('guild', r.guild_id, 'score', r.score_a || ':' || r.score_b, 'status', r.status)), '[]'::jsonb)
                                           from public.fixture_reports r where r.fixture_id = p_fixture)));
  return v_match;
end;
$$;

-- Owner: матчқа толық экран видеосын / стрим жазбасын талап ету
create function public.a782_admin_set_fixture_video(p_actor uuid, p_fixture uuid, p_required boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f record;
begin
  if p_required is null then raise exception 'Мән керек' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  perform 1 from public.tournaments where id = f.tournament_id for update;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Тек расталмаған матч' using errcode = 'P0001'; end if;
  update public.tournament_fixtures set require_video = p_required where id = p_fixture;
  if p_required and f.review <> 'evidence_requested'
     and exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending')
     and not exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and r.proof_kind in ('video', 'stream'))
     and not exists (select 1 from public.fixture_evidence e where e.fixture_id = p_fixture and e.kind in ('video', 'stream')) then
    update public.tournament_fixtures set review = 'evidence_requested', review_note = 'Толық экран видеосы не стрим жазбасы міндетті' where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.review', jsonb_build_object('tournament', (select title from public.tournaments where id = f.tournament_id), 'round', f.round,
              'decision', 'request_evidence', 'reason', 'Толық экран видеосы не стрим жазбасы міндетті', 'video', true))
       from unnest(array[f.guild_a, f.guild_b]) g;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'fixture.video_rule', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'required', p_required));
end;
$$;

-- Owner: жалған нәтиже расталса — ескерту не турнирден шеттету.
-- Шеттетуде гильдияның қалған матчтары 0:3 техникалық жеңіліс ретінде расталады (плей-оффта қарсылас өтеді),
-- тіркеуі 'withdrawn' болады: жаңа матч, есеп, орын және рейтинг ұпайы оған берілмейді. Қайтарылмайды.
create function public.a782_admin_sanction_guild(p_actor uuid, p_tournament uuid, p_guild uuid, p_kind text, p_reason text, p_fixture uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  fx record;
  n int := 0;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if coalesce(p_kind, '') not in ('warning', 'disqualify') then raise exception 'Түрі: warning не disqualify' using errcode = '22023'; end if;
  if length(v_reason) not between 5 and 500 then raise exception 'Себебін толық жазыңыз (5–500 таңба)' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Тек жүріп жатқан турнирде' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = p_tournament and r.guild_id = p_guild and r.status = 'approved') then
    raise exception 'Гильдия бұл турнирде қатыспайды не бұрын шеттетілген' using errcode = 'P0001';
  end if;
  if p_fixture is not null and not exists (select 1 from public.tournament_fixtures x where x.id = p_fixture and x.tournament_id = p_tournament and p_guild in (x.guild_a, x.guild_b)) then
    raise exception 'Матч осы гильдияныкі емес' using errcode = '22023';
  end if;
  if p_kind = 'disqualify' and exists (
       select 1 from public.tournament_fixtures x join public.tournament_matches m on m.id = x.match_id
         join public.tournament_brackets b on b.tournament_id = x.tournament_id
        where x.tournament_id = p_tournament and x.status = 'confirmed' and x.bracket_round is not null
          and (b.size >> x.bracket_round) > 1
          and p_guild = case when m.score_a > m.score_b then x.guild_a else x.guild_b end
          and not exists (select 1 from public.tournament_fixtures y where y.tournament_id = p_tournament
                           and y.bracket_round = x.bracket_round + 1 and y.bracket_slot = x.bracket_slot / 2)) then
    raise exception 'Гильдия келесі турды күтіп тұр: қатар матч расталып, келесі матч құрылғаннан кейін шеттетіңіз (әзірге ескерту беруге болады)' using errcode = 'P0001';
  end if;
  insert into public.guild_sanctions (tournament_id, guild_id, fixture_id, kind, reason, created_by) values (p_tournament, p_guild, p_fixture, p_kind, v_reason, p_actor);
  if p_kind = 'disqualify' then
    for fx in select x.id, x.guild_a from public.tournament_fixtures x
               where x.tournament_id = p_tournament and x.status = 'scheduled' and p_guild in (x.guild_a, x.guild_b)
               order by x.bracket_round nulls last, x.created_at loop
      perform set_config('a782.resolving', 'on', true);
      perform public.a782_admin_confirm_fixture(p_actor, fx.id, case when fx.guild_a = p_guild then 0 else 3 end, case when fx.guild_a = p_guild then 3 else 0 end);
      perform set_config('a782.resolving', '', true);
      n := n + 1;
    end loop;
    update public.tournament_registrations set status = 'withdrawn', decided_at = now(), decided_by = p_actor
     where tournament_id = p_tournament and guild_id = p_guild and status = 'approved';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.sanction', 'tournament', p_tournament::text,
          jsonb_build_object('guild', p_guild, 'kind', p_kind, 'reason', v_reason, 'fixture', p_fixture, 'technical_losses', n));
  perform public.a782_notify_leader(p_guild, 'guild.sanction', jsonb_build_object('tournament', t.title, 'kind', p_kind, 'reason', v_reason));
  return n;
end;
$$;

-- Owner-ге Telegram хабары: дау туындаса не жаңа дәлел келсе. Бот алады да белгіні өшіреді (бір рет жіберіледі).
create function public.a782_owner_alerts_claim(p_limit integer)
returns jsonb
language sql
set search_path = ''
as $$
  with c as (
    select fx.id from public.tournament_fixtures fx
     where fx.owner_alert and fx.status = 'scheduled'
     order by fx.scheduled_at nulls last limit greatest(1, least(coalesce(p_limit, 10), 50))
       for update skip locked
  ), u as (
    update public.tournament_fixtures fx set owner_alert = false from c where fx.id = c.id
    returning fx.id, fx.tournament_id, fx.round, fx.review, fx.guild_a, fx.guild_b
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'tournament', t.title, 'round', u.round, 'review', u.review, 'a', ga.name, 'b', gb.name,
           'evidence', (select count(*) from public.fixture_evidence e where e.fixture_id = u.id))), '[]'::jsonb)
    from u join public.tournaments t on t.id = u.tournament_id join public.guilds ga on ga.id = u.guild_a join public.guilds gb on gb.id = u.guild_b
$$;

-- Гильдияның рейтинг тарихы (ашық): әр ұпай қай турнирден, қандай себеппен қосылғаны
create function public.a782_guild_rating_history(p_guild_slug text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('at', e.created_at, 'kind', e.kind, 'points', e.points, 'reason', e.reason,
           'tournament', t.title, 'tournament_slug', t.slug, 'game', e.game) order by e.created_at desc, e.id desc), '[]'::jsonb)
    from public.rating_events e join public.guilds g on g.id = e.guild_id left join public.tournaments t on t.id = e.tournament_id
   where g.slug = p_guild_slug and g.status = 'active'
$$;

-- Owner: тексеруді күтетін матчтар (бот пен сайт панелі үшін): даулы → дәлел күтуде → сәйкес есеп → бір есеп
create function public.a782_admin_review_queue()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.x order by q.ord, q.at nulls last), '[]'::jsonb) from (
    select case fx.review when 'disputed' then 0 when 'evidence_requested' then 1 when 'awaiting_owner' then 2 else 3 end as ord, fx.scheduled_at as at,
      jsonb_build_object('id', fx.id, 'tournament', t.title, 'tournament_id', t.id, 'round', fx.round, 'at', fx.scheduled_at, 'br', fx.bracket_round,
        'a', ga.name, 'b', gb.name, 'a_id', ga.id, 'b_id', gb.id, 'review', fx.review, 'review_note', fx.review_note, 'require_video', fx.require_video,
        'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'guild', g.name, 'guild_id', r.guild_id, 'score_a', r.score_a, 'score_b', r.score_b,
                                   'proof_url', r.proof_url, 'proof_kind', r.proof_kind, 'note', r.note, 'at', r.created_at) order by r.created_at), '[]'::jsonb)
                      from public.fixture_reports r join public.guilds g on g.id = r.guild_id where r.fixture_id = fx.id and r.status = 'pending'),
        'evidence', (select coalesce(jsonb_agg(jsonb_build_object('guild', g.name, 'url', e.url, 'kind', e.kind, 'note', e.note, 'at', e.created_at) order by e.created_at), '[]'::jsonb)
                       from public.fixture_evidence e join public.guilds g on g.id = e.guild_id where e.fixture_id = fx.id)) as x
      from public.tournament_fixtures fx join public.tournaments t on t.id = fx.tournament_id
      join public.guilds ga on ga.id = fx.guild_a join public.guilds gb on gb.id = fx.guild_b
     where t.status = 'ongoing' and fx.status = 'scheduled'
       and (fx.review <> 'open' or exists (select 1 from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending')
            or exists (select 1 from public.fixture_evidence e where e.fixture_id = fx.id))
  ) q
$$;

-- Owner: турнирдегі ескерту/шеттету тарихы
create function public.a782_admin_sanctions(p_tournament uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('guild', g.name, 'guild_id', s.guild_id, 'kind', s.kind, 'reason', s.reason, 'fixture', s.fixture_id, 'at', s.created_at)
                            order by s.created_at), '[]'::jsonb)
    from public.guild_sanctions s join public.guilds g on g.id = s.guild_id where s.tournament_id = p_tournament
$$;

create function public.a782_admin_cancel_fixture(p_actor uuid, p_fixture uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare f record;
begin
  if exists (select 1 from public.tournament_fixtures where id = p_fixture and bracket_round is not null) then
    raise exception 'Плей-офф торындағы матчты болдырмауға болмайды: уақытын өзгертіңіз не нәтижесін растаңыз' using errcode = 'P0001';
  end if;
  update public.tournament_fixtures set status = 'cancelled' where id = p_fixture and status = 'scheduled' returning * into f;
  if not found then raise exception 'Тек жоспарланған матч болдырылмайды' using errcode = 'P0001'; end if;
  update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_cancelled', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture));
end;
$$;

-- Жүйе: алдағы 60 минуттағы матчтар туралы бір рет ескерту (бот мерзімді шақырады)
create function public.a782_enqueue_fixture_reminders(p_minutes integer)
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

-- Оқу: турнир торы (жария; дәлел сілтемелері мен Telegram ID жоқ) және иесінің көрінісі
create function public.a782_tournament_fixtures(p_slug text, p_viewer uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', fx.id, 'round', fx.round, 'at', fx.scheduled_at, 'status', fx.status, 'br', fx.bracket_round, 'bs', fx.bracket_slot,
           'bracket_size', (select b.size from public.tournament_brackets b where b.tournament_id = fx.tournament_id),
           'a', jsonb_build_object('id', ga.id, 'slug', ga.slug, 'name', ga.name, 'logo_url', ga.logo_url),
           'b', jsonb_build_object('id', gb.id, 'slug', gb.slug, 'name', gb.name, 'logo_url', gb.logo_url),
           'score_a', m.score_a, 'score_b', m.score_b,
           'mine', (select m2.guild_id from public.guild_members m2 where m2.account_id = p_viewer and m2.role = 'leader' and m2.left_at is null and m2.guild_id in (fx.guild_a, fx.guild_b)),
           'review', fx.review, 'require_video', fx.require_video,
           'review_note', case when exists (select 1 from public.guild_members m5 where m5.account_id = p_viewer and m5.role = 'leader' and m5.left_at is null
                                            and m5.guild_id in (fx.guild_a, fx.guild_b)) then nullif(fx.review_note, '') end,
           'my_report', (select jsonb_build_object('status', r.status, 'score_a', r.score_a, 'score_b', r.score_b, 'proof_kind', r.proof_kind) from public.fixture_reports r
                          join public.guild_members m3 on m3.guild_id = r.guild_id and m3.account_id = p_viewer and m3.role = 'leader' and m3.left_at is null
                          where r.fixture_id = fx.id order by r.created_at desc limit 1)
         ) order by fx.scheduled_at nulls last, fx.created_at), '[]'::jsonb)
    from public.tournaments t join public.tournament_fixtures fx on fx.tournament_id = t.id and fx.status <> 'cancelled'
    join public.guilds ga on ga.id = fx.guild_a join public.guilds gb on gb.id = fx.guild_b
    left join public.tournament_matches m on m.id = fx.match_id
   where t.slug = p_slug and t.status <> 'draft'
$$;

create function public.a782_admin_fixtures(p_tournament uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', fx.id, 'round', fx.round, 'at', fx.scheduled_at, 'status', fx.status, 'br', fx.bracket_round, 'bs', fx.bracket_slot,
           'bracket_size', (select b.size from public.tournament_brackets b where b.tournament_id = fx.tournament_id), 'a', ga.name, 'b', gb.name, 'a_id', ga.id, 'b_id', gb.id,
           'score_a', m.score_a, 'score_b', m.score_b,
           'review', fx.review, 'review_note', fx.review_note, 'require_video', fx.require_video,
           'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'guild', g.name, 'guild_id', r.guild_id, 'score_a', r.score_a, 'score_b', r.score_b, 'proof_url', r.proof_url,
                                   'proof_kind', r.proof_kind, 'note', r.note, 'status', r.status) order by r.created_at), '[]'::jsonb)
                         from public.fixture_reports r join public.guilds g on g.id = r.guild_id where r.fixture_id = fx.id),
           'evidence', (select coalesce(jsonb_agg(jsonb_build_object('guild', g.name, 'url', e.url, 'kind', e.kind, 'note', e.note, 'at', e.created_at) order by e.created_at), '[]'::jsonb)
                         from public.fixture_evidence e join public.guilds g on g.id = e.guild_id where e.fixture_id = fx.id),
           'time_requests', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'guild', g.name, 'at', q.proposed_at, 'reason', q.reason, 'status', q.status) order by q.created_at), '[]'::jsonb)
                         from public.fixture_time_requests q join public.guilds g on g.id = q.guild_id where q.fixture_id = fx.id)
         ) order by fx.scheduled_at nulls last, fx.created_at), '[]'::jsonb)
    from public.tournament_fixtures fx join public.guilds ga on ga.id = fx.guild_a join public.guilds gb on gb.id = fx.guild_b
    left join public.tournament_matches m on m.id = fx.match_id
   where fx.tournament_id = p_tournament
$$;

-- ---------- 4. Бар функцияларға басшы құқығының тексерісі (түпнұсқа + бір жол) ----------
create or replace function public.a782_update_guild_profile(
  p_actor uuid, p_actor_kind text, p_guild uuid, p_name text, p_description text,
  p_telegram_url text, p_accent_color text
)
returns void
language plpgsql
set search_path = ''
as $$
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  if p_actor_kind = 'guild_leader' then
    if exists (select 1 from public.guilds g where g.id = p_guild and (g.name is distinct from btrim(p_name)
               or g.description is distinct from coalesce(p_description, '') or g.telegram_url is distinct from nullif(btrim(p_telegram_url), ''))) then
      perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'edit_description');
    end if;
    if exists (select 1 from public.guilds g where g.id = p_guild and g.accent_color is distinct from nullif(btrim(p_accent_color), '')) then
      perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'edit_color');
    end if;
  end if;
  update public.guilds
     set name = btrim(p_name),
         description = coalesce(p_description, ''),
         telegram_url = nullif(btrim(p_telegram_url), ''),
         accent_color = nullif(btrim(p_accent_color), '')
   where id = p_guild and status <> 'archived';
  if not found then
    raise exception 'Гильдия табылмады' using errcode = 'P0002';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.profile_updated', 'guild', p_guild::text, jsonb_build_object('name', btrim(p_name)));
end;
$$;

create or replace function public.a782_set_guild_media(p_actor uuid, p_actor_kind text, p_guild uuid, p_kind text, p_url text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  v_old text;
  v_prefix text;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, case when p_kind = 'banner' then 'edit_banner' else 'edit_logo' end);
  if p_kind is null or p_kind not in ('logo', 'banner') then
    raise exception 'Сурет түрі дұрыс емес' using errcode = '22023';
  end if;
  v_prefix := public.a782_media_prefix();
  -- Тек біздің жобаның Storage хосты + guild-media bucket + осы гильдияның UUID папкасы + тиісті түр + кездейсоқ атау
  if p_url is not null then
    if v_prefix is null then
      raise exception 'Storage мекенжайы бапталмаған (a782_settings.storage_origin)' using errcode = '55000';
    end if;
    if left(p_url, length(v_prefix)) <> v_prefix
       or substr(p_url, length(v_prefix) + 1) !~ ('^guilds/' || p_guild::text || '/' || p_kind || '-[a-f0-9]{16,64}\.(png|jpg|webp)$') then
      raise exception 'Сурет сілтемесі тек осы гильдияның Storage папкасынан болуы керек' using errcode = '23514';
    end if;
    if exists (select 1 from public.guild_media_cleanup c where right(p_url, length(c.object_path) + 1) = '/' || c.object_path) then
      raise exception 'Бұл файл өшіру кезегінде, жаңасын жүктеңіз' using errcode = '23514';
    end if;
  end if;
  if p_kind = 'logo' then
    select logo_url into v_old from public.guilds where id = p_guild and status <> 'archived' for update;
    if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
    update public.guilds set logo_url = p_url where id = p_guild;
  elsif p_kind = 'banner' then
    select banner_url into v_old from public.guilds where id = p_guild and status <> 'archived' for update;
    if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
    update public.guilds set banner_url = p_url where id = p_guild;
  else
    raise exception 'Сурет түрі дұрыс емес' using errcode = '22023';
  end if;
  -- Ескі файл осы транзакцияда кезекке түседі (тек біздің bucket-тағы, осы гильдияның жолы болса)
  if v_old is not null and v_old is distinct from p_url and v_prefix is not null and left(v_old, length(v_prefix)) = v_prefix
     and substr(v_old, length(v_prefix) + 1) ~ ('^guilds/' || p_guild::text || '/(logo|banner)-[a-f0-9]{16,64}\.(png|jpg|webp)$') then
    insert into public.guild_media_cleanup (object_path, reason)
    values (substr(v_old, length(v_prefix) + 1), case when p_url is null then 'removed' else 'replaced' end)
    on conflict (object_path) do nothing;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.media_updated', 'guild', p_guild::text, jsonb_build_object('kind', p_kind));
  return v_old;
end;
$$;

create or replace function public.a782_decide_application(p_actor uuid, p_actor_kind text, p_application uuid, p_approve boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_guild uuid;
  v_account uuid;
  v_status text;
begin
  if p_approve is null then
    raise exception 'Шешім көрсетілмеген' using errcode = '22023';
  end if;
  select guild_id, account_id, status into v_guild, v_account, v_status
    from public.guild_applications where id = p_application for update;
  if not found or v_status <> 'pending' then
    raise exception 'Өтінім табылмады немесе бұрын қаралған' using errcode = 'P0002';
  end if;
  perform public.a782_require_manager(v_guild, p_actor, p_actor_kind,
    case when p_approve then 'grow' else 'reduce' end);
  perform public.a782_require_perm(v_guild, p_actor, p_actor_kind, 'applications');
  if p_approve then
    -- Қабылдау сәтінде қайта тексеру: адам белсенді, гильдия белсенді және одақта
    perform 1 from public.accounts a where a.id = v_account and a.status = 'active' for share;
    if not found then
      raise exception 'Аккаунт бұғатталған' using errcode = '42501';
    end if;
    if not exists (select 1 from public.guilds g where g.id = v_guild and g.status = 'active')
       or not exists (select 1 from public.guild_alliance_memberships am where am.guild_id = v_guild and am.left_at is null) then
      raise exception 'Гильдия белсенді емес немесе одақта жоқ' using errcode = 'P0001';
    end if;
  end if;
  if p_approve then
    insert into public.guild_members (guild_id, account_id, role) values (v_guild, v_account, 'member');
  end if;
  update public.guild_applications
     set status = case when p_approve then 'approved' else 'rejected' end,
         decided_at = now(), decided_by = p_actor
   where id = p_application;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, case when p_approve then 'guild.application_approved' else 'guild.application_rejected' end,
          'guild', v_guild::text, jsonb_build_object('account', v_account));
end;
$$;

create or replace function public.a782_manage_member(
  p_actor uuid, p_actor_kind text, p_guild uuid, p_target uuid, p_action text, p_reason text
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_role text;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind,
    case when p_action = 'promote' then 'grow' else 'reduce' end);
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, case when p_action in ('promote', 'demote') then 'deputy' else 'members' end);
  select role into v_role from public.guild_members
   where guild_id = p_guild and account_id = p_target and left_at is null for update;
  if v_role is null then
    raise exception 'Мүше табылмады' using errcode = 'P0002';
  end if;
  if v_role = 'leader' then
    raise exception 'Басшыны бұл әрекетпен өзгертуге болмайды: басшылықты беріңіз' using errcode = 'P0001';
  end if;
  if p_action = 'promote' and v_role = 'member' then
    update public.guild_members set role = 'deputy' where guild_id = p_guild and account_id = p_target and left_at is null;
  elsif p_action = 'demote' and v_role = 'deputy' then
    update public.guild_members set role = 'member' where guild_id = p_guild and account_id = p_target and left_at is null;
  elsif p_action = 'remove' then
    update public.guild_members set left_at = now() where guild_id = p_guild and account_id = p_target and left_at is null;
  else
    raise exception 'Әрекет дұрыс емес' using errcode = '22023';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.member_' || p_action, 'guild', p_guild::text,
          jsonb_build_object('account', p_target, 'reason', nullif(btrim(p_reason), '')));
end;
$$;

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
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'tournaments'); -- гильдия құлыпталады (бірінші)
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
  perform public.a782_require_perm(v_guild, p_actor, p_actor_kind, 'withdraw');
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
  perform public.a782_require_perm(r.guild_id, p_actor, p_actor_kind, 'tournaments');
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
  if exists (select 1 from public.tournament_fixtures fx where fx.tournament_id = p_tournament and fx.status = 'scheduled'
               and (fx.review <> 'open' or exists (select 1 from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending'))) then
    raise exception 'Турнирде шешілмеген есеп не дау бар: алдымен оларды шешіңіз' using errcode = 'P0001';
  end if;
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


-- ---------- 5. Қауіпсіздік: RLS, тек service_role ----------
do $$
declare t text;
begin
  foreach t in array array['guild_leader_permissions', 'a782_notifications', 'tournament_fixtures', 'fixture_reports', 'fixture_time_requests', 'tournament_brackets',
                           'fixture_evidence', 'guild_sanctions'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated, service_role', t);
    execute format('grant select, insert, update on table public.%I to service_role', t);
  end loop;
end $$;
-- Дәлел мен жаза тек қосылады; есепте тек шешім бағандары өзгереді (триггер де тексереді)
revoke update on table public.fixture_evidence, public.guild_sanctions from service_role;
revoke update on table public.fixture_reports from service_role;
grant update (status, decided_at, decided_by) on table public.fixture_reports to service_role;
grant delete on table public.guild_leader_permissions to service_role;

do $$
declare f text;
begin
  foreach f in array array[
    'public.a782_perm_keys()',
    'public.a782_leader_can(uuid, uuid, text)',
    'public.a782_require_perm(uuid, uuid, text, text)',
    'public.a782_leader_perms_reset()',
    'public.a782_leader_permissions(uuid)',
    'public.a782_admin_set_leader_perms(uuid, uuid, text[])',
    'public.a782_admin_assign_leader(uuid, uuid, uuid, text[], text)',
    'public.a782_admin_account_by_telegram(bigint)',
    'public.a782_admin_audit_recent(integer, uuid)',
    'public.a782_notify_leader(uuid, text, jsonb)',
    'public.a782_notifications_claim(integer)',
    'public.a782_notifications_result(bigint, integer, boolean, text)',
    'public.a782_admin_create_fixture(uuid, uuid, uuid, uuid, text, timestamptz)',
    'public.a782_admin_reschedule_fixture(uuid, uuid, timestamptz)',
    'public.a782_submit_fixture_report(uuid, text, uuid, uuid, integer, integer, text, text, text)',
    'public.a782_fixture_review_refresh(uuid)',
    'public.a782_integrity_guard()',
    'public.a782_submit_fixture_evidence(uuid, text, uuid, uuid, text, text, text)',
    'public.a782_admin_resolve_fixture(uuid, uuid, text, integer, integer, text)',
    'public.a782_admin_set_fixture_video(uuid, uuid, boolean)',
    'public.a782_admin_sanction_guild(uuid, uuid, uuid, text, text, uuid)',
    'public.a782_admin_review_queue()',
    'public.a782_owner_alerts_claim(integer)',
    'public.a782_guild_rating_history(text)',
    'public.a782_admin_sanctions(uuid)',
    'public.a782_request_fixture_time(uuid, text, uuid, uuid, timestamptz, text)',
    'public.a782_admin_decide_time_request(uuid, uuid, boolean)',
    'public.a782_admin_confirm_fixture(uuid, uuid, integer, integer)',
    'public.a782_admin_cancel_fixture(uuid, uuid)',
    'public.a782_enqueue_fixture_reminders(integer)',
    'public.a782_tournament_fixtures(text, uuid)',
    'public.a782_admin_fixtures(uuid)',
    'public.a782_bracket_round_name(integer, integer)',
    'public.a782_admin_create_bracket(uuid, uuid, uuid[], timestamptz, integer)',
    'public.a782_admin_correct_fixture(uuid, uuid, integer, integer, text)'
  ] loop
    execute 'revoke all on function ' || f || ' from public, anon, authenticated';
    execute 'grant execute on function ' || f || ' to service_role';
  end loop;
end $$;
revoke all on function public.a782_leader_perms_reset() from service_role;
revoke all on function public.a782_integrity_guard() from service_role;

commit;
