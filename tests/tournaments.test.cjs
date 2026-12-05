// Турнирлер және ойын бойынша тәуелсіз рейтинг: нақты SQL (жергілікті PostgreSQL) арқылы API тесттері.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_tournament_api_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const tgKey = ch => "IBX-" + ch.repeat(32);
const rid = () => require("node:crypto").randomUUID();

let s, admin, A, B, C, D, ff1, ff2, so1, cup;
const ids = {};

test.before(async () => {
  if (!ready) return;
  const dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  s = await start(dir, { SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  await s.call("POST", "/api/register", owner); await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  admin = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
  const login = async ch => s.auth((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey(ch) })).body.token);
  A = await login("A"); B = await login("B"); C = await login("C"); D = await login("D"); // Telegram 111, 222, 333, 444
  const mk = async (slug, game, tg) => (await s.call("POST", "/api/admin/guilds", { slug, name: slug.toUpperCase(), game, leaderTelegramId: tg, leaderName: "L" + tg }, admin)).body.id;
  ff1 = await mk("ff-one", "Free Fire", 111); ff2 = await mk("ff-two", "Free Fire", 222); so1 = await mk("so-one", "Standoff 2", 333);
  // D екі ойында: ff-one және so-one мүшесі
  for (const g of [ff1, so1]) {
    const app = (await s.call("POST", `/api/guilds/${g}/apply`, { message: "hi" }, D)).body.application;
    assert.equal((await s.call("POST", `/api/guilds/applications/${app}/decide`, { approve: true }, admin)).status, 200);
  }
  for (const [k, g, h] of [["A", ff1, A], ["B", ff2, B]]) ids[k] = (await s.call("GET", `/api/guilds/${g}/manage`, undefined, h)).body.members.find(m => m.role === "leader").account_id;
  ids.D = (await s.call("GET", `/api/guilds/${ff1}/manage`, undefined, A)).body.members.find(m => m.role === "member").account_id;
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("ойыншы әр ойында бір гильдияда: D екінші Free Fire гильдиясына кіре алмайды", opts, async () => {
  const ap = await s.call("POST", `/api/guilds/${ff2}/apply`, { message: "x" }, D);
  if (ap.status === 200) assert.equal((await s.call("POST", `/api/guilds/applications/${ap.body.application}/decide`, { approve: true }, admin)).status, 409, "бір ойын бойынша екінші гильдия");
  else assert.equal(ap.status, 409, "өтінімнің өзі тоқтатылды: " + JSON.stringify(ap.body));
  assert.equal(sql(`select count(*) from public.guild_members m join public.accounts a on a.id = m.account_id where a.telegram_id = 444 and m.left_at is null`).out, "2", "D — екі түрлі ойында екі гильдияда");
});

test("турнир: жоба жасырын; тек өз ойынының тізімінде; басқа ойынның гильдиясы тіркелмейді", opts, async () => {
  assert.equal((await s.call("POST", "/api/admin/tournaments", { slug: "ff-cup", title: "FF Cup", game: "free-fire", startsAt: "2030-01-01T10:00:00Z", rosterMin: 1, rosterMax: 2, substitutesMax: 1, maxGuilds: 8 }, A)).status, 403, "басшы турнир құра алмайды");
  const c = await s.call("POST", "/api/admin/tournaments", { slug: "ff-cup", title: "FF Cup", game: "free-fire", startsAt: "2030-01-01T10:00:00Z", rosterMin: 1, rosterMax: 2, substitutesMax: 1, maxGuilds: 8 }, admin);
  assert.equal(c.status, 200, JSON.stringify(c.body)); cup = c.body.id;
  assert.deepEqual((await s.call("GET", "/api/games/free-fire/tournaments")).body.tournaments, [], "жоба көрінбейді");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/status`, { status: "registration" }, admin)).status, 200);
  assert.equal((await s.call("GET", "/api/games/free-fire/tournaments")).body.tournaments.length, 1);
  assert.deepEqual((await s.call("GET", "/api/games/standoff-2/tournaments")).body.tournaments, [], "Standoff 2 бөлімінде Free Fire турнирі жоқ");
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: so1 }, C)).status, 400, "басқа ойынның гильдиясы");
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: ff2 }, A)).status, 403, "бөтен басшы");
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: ff1 }, A)).status, 200);
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: ff2 }, B)).status, 200);
});

test("тіркеу: құрам міндетті емес; иесі қабылдайды; матчтар гильдияға есептеледі; нәтижеде басқа ойын жоқ", opts, async () => {
  const det = (await s.call("GET", "/api/tournaments/ff-cup", undefined, A)).body.tournament;
  assert.equal(det.my.guild.slug, "ff-one"); assert.ok(det.my.registration.id);
  assert.ok(!/(111|222|333|444)\b/.test(JSON.stringify(det)), "Telegram ID жоқ");
  const regA = det.my.registration.id;
  const regB = (await s.call("GET", "/api/tournaments/ff-cup", undefined, B)).body.tournament.my.registration.id;
  // Құрам міндетті емес: B құрамсыз қабылданады; құрам API-і болашаққа сақталған (A үшін әлі жұмыс істейді)
  assert.equal((await s.call("PUT", `/api/tournaments/registrations/${regA}/roster`, { main: [ids.A, ids.B] }, A)).status, 400, "басқа гильдияның басшысы құрамға кірмейді");
  assert.equal((await s.call("PUT", `/api/tournaments/registrations/${regA}/roster`, { main: [ids.A, ids.D] }, A)).status, 200);
  for (const reg of [regA, regB]) assert.equal((await s.call("POST", `/api/admin/tournaments/registrations/${reg}/decide`, { approve: true }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 1, scoreB: 0, requestId: rid() }, admin)).status, 409, "басталмаған турнир");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/status`, { status: "ongoing" }, admin)).status, 200);
  // Мерзімдер: жария бетте көрінеді; басталғаннан кейін тек себебімен, тек иесі
  assert.deepEqual((await s.call("GET", "/api/tournaments/ff-cup")).body.tournament.meta, { late_wait_minutes: 15, report_deadline_minutes: 60, byes: [] });
  assert.equal((await s.call("PUT", `/api/admin/tournaments/${cup}/timing`, { lateWaitMinutes: 10, reportDeadlineMinutes: 45 }, admin)).status, 400, "басталған: себеп керек");
  assert.equal((await s.call("PUT", `/api/admin/tournaments/${cup}/timing`, { lateWaitMinutes: 10, reportDeadlineMinutes: 45, reason: "Лидерлермен келісілді" }, A)).status, 403);
  assert.equal((await s.call("PUT", `/api/admin/tournaments/${cup}/timing`, { lateWaitMinutes: 10, reportDeadlineMinutes: 5, reason: "Лидерлермен келісілді" }, admin)).status, 400, "шектен тыс");
  assert.equal((await s.call("PUT", `/api/admin/tournaments/${cup}/timing`, { lateWaitMinutes: 10, reportDeadlineMinutes: 45, reason: "Лидерлермен келісілді" }, admin)).status, 200);
  assert.equal((await s.call("GET", "/api/tournaments/ff-cup")).body.tournament.meta.report_deadline_minutes, 45);
  assert.equal((await s.call("GET", `/api/admin/tournaments/${cup}/fixtures`, undefined, admin)).body.meta.late_wait_minutes, 10);
  // Матчтар гильдияға есептеледі
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: so1, scoreA: 1, scoreB: 0, requestId: rid() }, admin)).status, 400, "басқа ойынның гильдиясы");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 1, scoreB: 0, requestId: rid() }, A)).status, 403);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: -1, scoreB: 0, requestId: rid() }, admin)).status, 400);
  // Қайталанатын сұраныс: requestId жоқ — 400; сол requestId қайта жіберілсе — сол матч, жаңасы жазылмайды; басқа деректермен — 409
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 3, scoreB: 1, round: "1" }, admin)).status, 400, "requestId міндетті");
  const key = rid();
  const first = await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 3, scoreB: 1, round: "1", requestId: key }, admin);
  assert.equal(first.status, 200); assert.equal(first.body.replayed, false);
  const again = await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 3, scoreB: 1, round: "1", requestId: key }, admin);
  assert.equal(again.status, 200); assert.equal(again.body.replayed, true); assert.equal(again.body.id, first.body.id, "сол матч қайтарылды");
  const both = await Promise.all([0, 1].map(() => s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 3, scoreB: 1, round: "1", requestId: key }, admin)));
  assert.deepEqual(both.map(x => x.body.id), [first.body.id, first.body.id], "қатар екі рет басу да бір матч");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 0, scoreB: 1, round: "1", requestId: key }, admin)).status, 409, "кілт басқа нәтижемен");
  assert.equal(sql(`select count(*) from public.tournament_matches where tournament_id = '${cup}'`).out, "1");
  // Сол жұпты басқа тур атауымен қолмен қайта енгізу — 409 (ұпай екі еселенбейді); заңды қайта ойын — тек арнайы әрекет, себебімен
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff2, guildB: ff1, scoreA: 9, scoreB: 0, round: "қате", requestId: rid() }, admin)).status, 409);
  const rkey = rid(), reason = "Сервер үзілді, лидерлер келісіп қайта ойнады";
  assert.equal((await s.call("POST", `/api/admin/tournaments/matches/${first.body.id}/replay`, { scoreA: 2, scoreB: 0, reason: "", requestId: rkey }, admin)).status, 400, "себеп міндетті");
  assert.equal((await s.call("POST", `/api/admin/tournaments/matches/${first.body.id}/replay`, { scoreA: false, scoreB: true, reason: "Сервер үзілді, қайта ойналды", requestId: rid() }, admin)).status, 400, "true/false есеп емес");
  assert.equal((await s.call("POST", `/api/admin/tournaments/matches/${first.body.id}/replay`, { scoreA: 2, scoreB: 0, reason, requestId: rkey }, A)).status, 403);
  const rp = await s.call("POST", `/api/admin/tournaments/matches/${first.body.id}/replay`, { scoreA: 2, scoreB: 0, reason, requestId: rkey }, admin);
  assert.equal(rp.status, 200); assert.equal(rp.body.replayed, false);
  const rp2 = await s.call("POST", `/api/admin/tournaments/matches/${first.body.id}/replay`, { scoreA: 2, scoreB: 0, reason, requestId: rkey }, admin);
  assert.equal(rp2.body.id, rp.body.id, "қайта жіберу — сол қайта ойын");
  assert.equal(sql(`select count(*) || ':' || bool_and(replay_of = '${first.body.id}') from public.tournament_matches where tournament_id = '${cup}'`).out, "1:true");
  // Өшірілгеннен кейін жұп қайта енгізіледі
  assert.equal((await s.call("DELETE", `/api/admin/tournaments/matches/${rp.body.id}`, undefined, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/matches`, { guildA: ff1, guildB: ff2, scoreA: 2, scoreB: 0, round: "1", requestId: rid() }, admin)).status, 200);
  const st = (await s.call("GET", "/api/tournaments/ff-cup")).body.tournament;
  assert.deepEqual(st.standings.map(x => [x.slug, x.wins, x.draws, x.losses]), [["ff-one", 1, 0, 0], ["ff-two", 0, 0, 1]]);
  assert.equal(st.matches.length, 1);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/results`, { results: [{ guildId: so1, place: 1 }] }, admin)).status, 400, "Standoff 2 гильдиясы Free Fire нәтижесіне кірмейді");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/results`, { results: [{ guildId: ff1, place: 1 }, { guildId: ff2, place: 2 }] }, admin)).status, 200);
});

test("рейтинг: формула бекітілмейінше ұпай жоқ; бекітілгеннен кейін тек Free Fire рейтингі өзгереді", opts, async () => {
  assert.deepEqual((await s.call("GET", "/api/games/free-fire/rating")).body.entries, [], "бос рейтинг (жалған орын жоқ)");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/award`, {}, admin)).status, 409, "формула бекітілмеген");
  const f = await s.call("POST", "/api/admin/rating-formulas", { game: "free-fire", config: { places: [100, 60], participation: 10, min_guilds: 2 }, note: "test" }, admin);
  assert.equal(f.status, 200);
  assert.equal((await s.call("POST", "/api/admin/rating-formulas", { game: "free-fire", config: { places: [10, 60], participation: 10, min_guilds: 2 } }, admin)).status, 400, "өсетін кесте");
  assert.equal((await s.call("POST", `/api/admin/rating-formulas/${f.body.id}/approve`, {}, admin)).status, 400, "растаусыз бекітілмейді");
  assert.equal((await s.call("POST", `/api/admin/rating-formulas/${f.body.id}/approve`, { confirm: true }, A)).status, 403);
  assert.equal((await s.call("POST", `/api/admin/rating-formulas/${f.body.id}/approve`, { confirm: true }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/award`, {}, admin)).body.events, 4);
  const ff = (await s.call("GET", "/api/games/free-fire/rating")).body;
  assert.equal(ff.formula_version, 1);
  assert.deepEqual(ff.entries.map(e => [e.slug, e.points, e.rank]), [["ff-one", 110, 1], ["ff-two", 70, 2]]);
  assert.deepEqual([ff.entries[0].wins, ff.entries[1].losses], [1, 1], "жеңіс/жеңіліс рейтингте");
  // Басшы баннерді ауыстырғанда рейтинг карточкасы бірден жаңарады (кэш тазаланады)
  assert.equal(ff.entries[0].banner_url, null);
  const url = `${SUPA}/storage/v1/object/public/guild-media/guilds/${ff1}/banner-${"a".repeat(32)}.png`;
  sql(`update public.guilds set banner_url = '${url}' where id = '${ff1}'`);
  assert.equal((await s.call("DELETE", `/api/guilds/${ff1}/media/logo`, undefined, A)).status, 200, "медиа өзгерісі кэшті тазалайды");
  assert.equal((await s.call("GET", "/api/games/free-fire/rating")).body.entries[0].banner_url, url);
  const so = (await s.call("GET", "/api/games/standoff-2/rating")).body;
  assert.deepEqual(so.entries, [], "Standoff 2 рейтингіне Free Fire нәтижесі әсер етпеді");
  assert.equal((await s.call("GET", "/api/games/standoff-2/guilds")).body.guilds.find(g => g.slug === "so-one").points, 0);
  const games = (await s.call("GET", "/api/games")).body.games;
  assert.equal(games[0].slug, "free-fire"); assert.equal(games.find(g => g.slug === "standoff-2").formula_version, null);
  assert.equal(sql("select count(*) from public.rating_events e join public.guilds g on g.id = e.guild_id where g.game <> e.game").out, "0");
});

test("иесінің панелі тек иесіне; бұрынғы /api/guilds басқа ойынды араластырмайды", opts, async () => {
  assert.equal((await s.call("GET", "/api/admin/tournaments?game=free-fire", undefined, A)).status, 403);
  const panel = (await s.call("GET", "/api/admin/tournaments?game=free-fire", undefined, admin)).body;
  assert.equal(panel.tournaments[0].registrations.length, 2); assert.equal(panel.formulas[0].status, "approved");
  const so = (await s.call("GET", "/api/admin/tournaments?game=standoff-2", undefined, admin)).body;
  assert.deepEqual(so.tournaments, []);
  assert.ok((await s.call("GET", "/api/guilds")).body.guilds.every(g => g.game === "Free Fire"));
});

test("иесі гильдияны тізімнен тікелей қосады (құрамсыз); ескі ?game=Free Fire сілтемесі жұмыс істейді", opts, async () => {
  const c = await s.call("POST", "/api/admin/tournaments", { slug: "ff-cup-2", title: "FF Cup 2", game: "free-fire", startsAt: "2031-01-01T10:00:00Z", rules: "Ойыншы саны: 4", maxGuilds: 4 }, admin);
  assert.equal(c.status, 200, JSON.stringify(c.body));
  const panel = (await s.call("GET", "/api/admin/tournaments?game=free-fire", undefined, admin)).body;
  assert.deepEqual(panel.guilds.map(g => g.name).sort(), ["FF-ONE", "FF-TWO"], "тек осы ойынның гильдиялары");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${c.body.id}/guilds`, { guildId: ff1 }, A)).status, 403);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${c.body.id}/guilds`, { guildId: so1 }, admin)).status, 400, "басқа ойын");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${c.body.id}/guilds`, { guildId: ff1 }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${c.body.id}/guilds`, { guildId: ff1 }, admin)).status, 409, "қайталап қосу");
  const t = (await s.call("GET", "/api/admin/tournaments?game=free-fire", undefined, admin)).body.tournaments.find(x => x.slug === "ff-cup-2");
  assert.deepEqual(t.registrations.map(r => r.status), ["approved"]);
  const legacy = await s.call("GET", "/api/guilds?game=Free%20Fire");
  assert.equal(legacy.status, 200); assert.equal(legacy.body.game.slug || legacy.body.game, legacy.body.game.slug ? "free-fire" : legacy.body.game);
});
