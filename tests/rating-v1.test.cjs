// R8 рейтинг v1: сынақ турнирі арқылы автоматты есептеу (нақты SQL, жергілікті PostgreSQL).
// Жеңіс +30 (расталған сәтте), 1/2/3-орын +100/+60/+30 (тор аяқталғанда автоматты), жеңіліс/BYE/техникалық — 0.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_rating_v1_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const tgKey = ch => "IBX-" + ch.repeat(32);
const GAMES = ["free-fire", "brawl-stars", "roblox", "minecraft", "clash-of-clans", "standoff-2"];
const V1 = { places: [100, 60, 30], participation: 0, min_guilds: 4, match_win: 30 };

let s, admin, L = {}, g = {}, tid;
const pts = slug => Number(sql(`select coalesce(sum(e.points), 0) from public.rating_events e join public.guilds x on x.id = e.guild_id where x.slug = '${slug}'`).out);
const fixtures = async () => (await s.call("GET", "/api/tournaments/v1-cup")).body.tournament.fixtures;
const confirm = (fx, a, b, who = admin) => s.call("POST", `/api/admin/tournaments/fixtures/${fx}/confirm`, { scoreA: a, scoreB: b }, who);

test.before(async () => {
  if (!ready) return;
  const dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  s = await start(dir, { SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  await s.call("POST", "/api/register", owner); await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  admin = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
  for (const [i, ch] of ["A", "B", "C", "D", "E"].entries()) {
    L[i + 1] = s.auth((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey(ch) })).body.token);
    g[i + 1] = (await s.call("POST", "/api/admin/guilds", { slug: "v1-g" + (i + 1), name: "V1 G" + (i + 1), game: "Free Fire", leaderTelegramId: 111 * (i + 1), leaderName: "L" + (i + 1) }, admin)).body.id;
  }
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("v1 формула 6 ойынға бекітіледі (тек Owner)", opts, async () => {
  for (const game of GAMES) {
    const f = await s.call("POST", "/api/admin/rating-formulas", { game, config: V1, note: "v1" }, admin);
    assert.equal(f.status, 200, game + " " + JSON.stringify(f.body));
    assert.equal((await s.call("POST", `/api/admin/rating-formulas/${f.body.id}/approve`, { confirm: true }, L[1])).status, 403, "басшы бекіте алмайды");
    assert.equal((await s.call("POST", `/api/admin/rating-formulas/${f.body.id}/approve`, { confirm: true }, admin)).status, 200);
  }
  const games = (await s.call("GET", "/api/games")).body.games;
  for (const game of GAMES) assert.equal(games.find(x => x.slug === game).formula_version, 1, game);
  assert.equal(sql("select count(*) from public.rating_formulas where status = 'approved' and config = '{\"type\":\"placement_table\",\"places\":[100,60,30],\"participation\":0,\"min_guilds\":4,\"match_win\":30}'::jsonb").out, "6");
});

test("сынақ турнирі: жеңіс +30 бірден, BYE/жеңіліс 0, қайта растау жоқ, түзету ұпайды ауыстырады, бот жолы", opts, async () => {
  tid = (await s.call("POST", "/api/admin/tournaments", { slug: "v1-cup", title: "V1 Cup", game: "free-fire", startsAt: "2031-03-01T10:00:00Z", maxGuilds: 8 }, admin)).body.id;
  await s.call("POST", `/api/admin/tournaments/${tid}/status`, { status: "registration" }, admin);
  for (let i = 1; i <= 5; i++) assert.equal((await s.call("POST", `/api/admin/tournaments/${tid}/guilds`, { guildId: g[i] }, admin)).status, 200);
  await s.call("POST", `/api/admin/tournaments/${tid}/status`, { status: "ongoing" }, admin);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${tid}/bracket`, { guilds: [g[1], g[2], g[3], g[4], g[5]], firstAt: "2031-03-01T12:00:00Z", gapMinutes: 30 }, admin)).status, 200);
  assert.equal(sql("select count(*) from public.rating_events").out, "0", "BYE үшін ұпай жоқ");
  let fx = await fixtures();
  const r1 = fx.find(f => f.br === 1), sf0 = fx.find(f => f.br === 2 && f.bs === 0);
  assert.deepEqual([r1.a.slug, r1.b.slug, sf0.a.slug, sf0.b.slug], ["v1-g4", "v1-g5", "v1-g1", "v1-g2"], "қатар BYE — жартылай финал бірден құрылды");
  // Екі басшы есеп жібереді, Owner сайттан растайды
  for (const [i, gi] of [[4, g[4]], [5, g[5]]]) assert.equal((await s.call("POST", `/api/tournaments/fixtures/${r1.id}/report`, { guildId: gi, scoreA: 2, scoreB: 1, proofUrl: "https://proof.example/r1.png" }, L[i])).status, 200);
  assert.equal((await confirm(r1.id, 2, 1, L[4])).status, 403, "басшы растай алмайды");
  assert.equal(pts("v1-g4"), 0, "растауға дейін ұпай жоқ");
  assert.equal((await confirm(r1.id, 2, 1)).status, 200);
  assert.deepEqual([pts("v1-g4"), pts("v1-g5")], [30, 0], "жеңіс +30, жеңіліс 0");
  assert.equal((await confirm(r1.id, 2, 1)).status, 409, "қайта растау жоқ");
  assert.equal(pts("v1-g4"), 30, "бір матчқа бір рет");
  const rating = (await s.call("GET", "/api/games/free-fire/rating")).body.entries;
  assert.deepEqual(rating.map(e => [e.slug, e.points]), [["v1-g4", 30]], "рейтинг бірден жаңарды");
  // Бот жолы: Owner боттан растайды — сол SQL функциясы
  sql(`set role service_role; select public.a782_admin_confirm_fixture(null, '${sf0.id}', 0, 2)`);
  assert.equal(pts("v1-g2"), 30, "боттан растау да +30");
  // Түзету: жеңімпаз ауысты — ұпай ауысады, тарих сақталады (+30, −30)
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${sf0.id}/correct`, { scoreA: 2, scoreB: 0, reason: "Скриншот бойынша түзетілді" }, admin)).status, 200);
  assert.deepEqual([pts("v1-g1"), pts("v1-g2")], [30, 0]);
  assert.equal(sql(`select string_agg(e.points::text, ',' order by e.id) from public.rating_events e where e.guild_id = '${g[2]}'`).out, "30,-30", "тарих өшпейді");
  fx = await fixtures();
  const sf1 = fx.find(f => f.br === 2 && f.bs === 1);
  assert.deepEqual([sf1.a.slug, sf1.b.slug], ["v1-g3", "v1-g4"], "жеңімпаз келесі кезеңге өтті");
  assert.equal((await confirm(sf1.id, 3, 0)).status, 200);
  assert.equal(pts("v1-g3"), 30);
});

test("шеттету: техникалық жеңіс 0, шеттетілгеннің матч ұпайы қайтарылады; финал → орындар мен бонус автоматты", opts, async () => {
  let fx = await fixtures();
  const fin = fx.find(f => f.br === 3 && f.bs === 0), third = fx.find(f => f.br === 3 && f.bs === 1);
  assert.deepEqual([fin.a.slug, fin.b.slug, third.a.slug, third.b.slug], ["v1-g1", "v1-g3", "v1-g2", "v1-g4"]);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${tid}/sanctions`, { guildId: g[4], kind: "disqualify", reason: "Жалған скриншот дәлелденді" }, admin)).status, 200);
  assert.deepEqual([pts("v1-g4"), pts("v1-g2")], [0, 0], "шеттетілгеннің +30 қайтарылды; ойналмаған техникалық жеңіс 0");
  assert.equal(sql(`select status from public.tournaments where id = '${tid}'`).out, "ongoing", "финал әлі ойналмаған");
  // Финал расталды → турнир аяқталады, 1–3 орын бонусы автоматты
  assert.equal((await confirm(fin.id, 2, 1)).status, 200);
  assert.equal(sql(`select status from public.tournaments where id = '${tid}'`).out, "finished");
  assert.equal(sql(`select string_agg(x.slug || ':' || r.place, ',' order by r.place) from public.tournament_results r join public.guilds x on x.id = r.guild_id where r.tournament_id = '${tid}'`).out,
    "v1-g1:1,v1-g3:2,v1-g2:3", "шеттетілгеннің орны бос");
  assert.deepEqual([1, 2, 3, 4, 5].map(i => pts("v1-g" + i)), [160, 30, 90, 0, 0], "g1: 30+30+100; g2: 30−30+0+30; g3: 30+60");
  const rating = (await s.call("GET", "/api/games/free-fire/rating")).body;
  assert.equal(rating.formula_version, 1);
  assert.deepEqual(rating.entries.map(e => [e.slug, e.points, e.rank]), [["v1-g1", 160, 1], ["v1-g3", 90, 2], ["v1-g2", 30, 3]]);
  // Қайталап есептеу жоқ
  assert.equal((await s.call("POST", `/api/admin/tournaments/${tid}/award`, {}, admin)).status, 409);
  assert.equal(sql("select count(*) from (select match_id from public.rating_events where kind = 'match_win' and points > 0 group by match_id having count(*) > 1) d").out, "0");
  assert.equal(sql("select count(*) from public.tournament_awards").out, "1");
  // Тарих гильдия бетінде
  const hist = (await s.call("GET", "/api/guilds/v1-g1")).body.ratingHistory;
  assert.deepEqual(hist.map(h => [h.kind, h.points]), [["tournament_place", 100], ["match_win", 30], ["match_win", 30]]);
  // Тарих өзгертілмейді
  assert.ok(sql("update public.rating_events set points = 999").error, "append-only");
});

test("4-тен аз гильдия: матч ұпайы берілмейді (min_guilds)", opts, async () => {
  const before = sql("select count(*) from public.rating_events").out;
  const t = (await s.call("POST", "/api/admin/tournaments", { slug: "v1-small", title: "V1 Small", game: "free-fire", startsAt: "2031-04-01T10:00:00Z", maxGuilds: 8 }, admin)).body.id;
  await s.call("POST", `/api/admin/tournaments/${t}/status`, { status: "registration" }, admin);
  for (const i of [1, 2, 3]) assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/guilds`, { guildId: g[i] }, admin)).status, 200);
  await s.call("POST", `/api/admin/tournaments/${t}/status`, { status: "ongoing" }, admin);
  const m = await s.call("POST", `/api/admin/tournaments/${t}/matches`, { guildA: g[1], guildB: g[2], scoreA: 2, scoreB: 0, requestId: require("node:crypto").randomUUID() }, admin);
  assert.equal(m.status, 200);
  assert.equal(sql("select count(*) from public.rating_events").out, before, "3 гильдия < 4: ұпай жоқ");
});
