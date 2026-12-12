// R10 Tournament Admin Control: тоқтату, техникалық жеңіліс, ауыстыру, алмастыру, уақыт, қайта ашу.
// Тек жаңа әрекеттер тексеріледі (бар функциялар өз тесттерінде).
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_tadmin_api_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const tgKey = ch => "IBX-" + ch.repeat(32);

let s, admin, A, t, g = {};
const fixtures = async () => (await s.call("GET", `/api/admin/tournaments/${t}/fixtures`, undefined, admin)).body.fixtures.filter(f => f.status !== "cancelled");
const at = (list, br, bs) => list.find(f => f.br === br && f.bs === bs);
const audit = action => Number(sql(`select count(*) from public.audit_log where action = '${action}' and details ? 'reason'`).out);
const R = { reason: "Owner шешімі" };

test.before(async () => {
  if (!ready) return;
  const dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  s = await start(dir, { SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  await s.call("POST", "/api/register", owner); await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  admin = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
  A = s.auth((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("A") })).body.token); // 111 — g1 басшысы
  for (const [i, tg] of [[1, 111], [2, 222], [3, 333], [4, 444], [5, 555], [6, 666]]) {
    g[i] = (await s.call("POST", "/api/admin/guilds", { slug: "ta-" + i, name: "TA" + i, game: "Free Fire", leaderTelegramId: tg, leaderName: "L" + tg }, admin)).body.id;
  }
  t = (await s.call("POST", "/api/admin/tournaments", { slug: "ta-cup", title: "TA Cup", game: "free-fire", startsAt: "2031-03-01T10:00:00Z", maxGuilds: 8 }, admin)).body.id;
  await s.call("POST", `/api/admin/tournaments/${t}/status`, { status: "registration" }, admin);
  for (let i = 1; i <= 6; i++) await s.call("POST", `/api/admin/tournaments/${t}/guilds`, { guildId: g[i] }, admin);
  await s.call("POST", `/api/admin/tournaments/${t}/status`, { status: "ongoing" }, admin);
  // 4 гильдиялық тор: слот 0 — g1:g2, слот 1 — g3:g4. g5, g6 — қабылданған қосалқы
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/bracket`, { guilds: [g[1], g[2], g[3], g[4]], firstAt: "2031-03-01T12:00:00Z", gapMinutes: 30 }, admin)).status, 200);
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("қолжетімділік: тек Owner, себеп міндетті", opts, async () => {
  const f = at(await fixtures(), 1, 0);
  const routes = [["POST", `/api/admin/tournaments/fixtures/${f.id}/forfeit`, { loserId: g[2] }], ["POST", `/api/admin/tournaments/fixtures/${f.id}/replace`, { oldGuildId: g[2], newGuildId: g[5] }],
    ["POST", `/api/admin/tournaments/fixtures/${f.id}/swap`, { guildId: g[2], otherFixtureId: f.id, otherGuildId: g[1] }], ["POST", `/api/admin/tournaments/fixtures/${f.id}/reopen`, {}],
    ["POST", `/api/admin/tournaments/${t}/pause`, { paused: true }]];
  for (const [m, url, b] of routes) {
    assert.equal((await s.call(m, url, { ...b, ...R }, A)).status, 403, "басшы: " + url);
    assert.equal((await s.call(m, url, { ...b, ...R })).status, 403, "кірмеген: " + url);
    assert.equal((await s.call(m, url, b, admin)).status, 400, "себепсіз: " + url);
  }
  assert.equal(Number(sql(`select count(*) from public.audit_log where action like 'tournament.fixture_%' and action <> 'tournament.fixture'`).out), 0, "ештеңе өзгермеді");
});

test("тоқтату: басшылар есеп жібере алмайды, Owner жалғастырады", opts, async () => {
  const f = at(await fixtures(), 1, 0);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/pause`, { paused: true, ...R }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/pause`, { paused: true, ...R }, admin)).status, 409, "екі рет тоқтамайды");
  const list = (await s.call("GET", "/api/admin/tournaments?game=free-fire", undefined, admin)).body.tournaments;
  assert.ok(list.find(x => x.id === t).paused_at, "панельде тоқтату күйі көрінеді");
  const rep = await s.call("POST", `/api/tournaments/fixtures/${f.id}/report`, { guildId: g[1], scoreA: 3, scoreB: 0, proofUrl: "https://proof.example/p.png" }, A);
  assert.equal(rep.status, 409, "тоқтағанда есеп қабылданбайды");
  assert.equal(sql(`select public.a782_enqueue_fixture_reminders(1440)`).out, "0", "тоқтағанда еске салу жоқ");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/pause`, { paused: false, ...R }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${f.id}/report`, { guildId: g[1], scoreA: 3, scoreB: 0, proofUrl: "https://proof.example/p.png" }, A)).status, 200, "жалғасқанда қабылданады");
  assert.equal(audit("tournament.paused") + audit("tournament.resumed"), 2);
});

test("уақыт: себебімен өзгереді, аудитте себеп бар", opts, async () => {
  const f = at(await fixtures(), 1, 1);
  assert.equal((await s.call("PUT", `/api/admin/tournaments/fixtures/${f.id}/time`, { at: "2031-03-02T18:00:00Z", reason: "x" }, admin)).status, 400, "қысқа себеп");
  assert.equal((await s.call("PUT", `/api/admin/tournaments/fixtures/${f.id}/time`, { at: "2031-03-02T18:00:00Z", ...R }, admin)).status, 200);
  assert.ok(new Date(at(await fixtures(), 1, 1).at).toISOString().startsWith("2031-03-02T18"));
  assert.equal(audit("tournament.fixture_time"), 1);
});

test("алмастыру: бір турдағы екі матч арасында, тор слоттары сақталады", opts, async () => {
  let fx = await fixtures();
  const f0 = at(fx, 1, 0), f1 = at(fx, 1, 1);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/swap`, { guildId: g[5], otherFixtureId: f1.id, otherGuildId: g[3], ...R }, admin)).status, 400, "g5 бұл матчта жоқ");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/swap`, { guildId: g[2], otherFixtureId: f1.id, otherGuildId: g[3], ...R }, admin)).status, 200);
  fx = await fixtures();
  assert.deepEqual([at(fx, 1, 0).a_id, at(fx, 1, 0).b_id], [g[1], g[3]]);
  assert.deepEqual([at(fx, 1, 1).a_id, at(fx, 1, 1).b_id], [g[2], g[4]]);
  assert.ok(new Date(at(fx, 1, 1).at).toISOString().startsWith("2031-03-02T18"), "уақыт сақталды");
  assert.equal(sql(`select count(*) from public.fixture_reports where status = 'pending'`).out, "0", "ескі матчтың есебі жабылды");
  assert.equal(audit("tournament.fixture_swap"), 1);
});

test("техникалық жеңіліс: 0:3, ұпайсыз, жеңімпаз келесі турды күтеді", opts, async () => {
  const f0 = at(await fixtures(), 1, 0); // g1 : g3
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/forfeit`, { loserId: g[5], ...R }, admin)).status, 400, "матчта жоқ гильдия");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/forfeit`, { loserId: g[3], ...R }, admin)).status, 200);
  const x = at(await fixtures(), 1, 0);
  assert.deepEqual([x.status, x.score_a, x.score_b], ["confirmed", 3, 0]);
  assert.equal(sql(`select technical from public.tournament_matches where id = (select match_id from public.tournament_fixtures where id = '${f0.id}')`).out, "t");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/forfeit`, { loserId: g[3], ...R }, admin)).status, 409, "екінші рет болмайды");
  assert.equal(audit("tournament.fixture_forfeit"), 1);
});

test("ауыстыру: қарсылас ауысады; торда «тірі» гильдия қойылмайды", opts, async () => {
  const f1 = at(await fixtures(), 1, 1); // g2 : g4
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f1.id}/replace`, { oldGuildId: g[4], newGuildId: g[1], ...R }, admin)).status, 409, "g1 келесі турды күтіп тұр");
  const other = (await s.call("POST", "/api/admin/guilds", { slug: "ta-x", name: "TAX", game: "Free Fire", leaderTelegramId: 777, leaderName: "L7" }, admin)).body.id;
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f1.id}/replace`, { oldGuildId: g[4], newGuildId: other, ...R }, admin)).status, 400, "турнирге қабылданбаған");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f1.id}/replace`, { oldGuildId: g[4], newGuildId: g[5], ...R }, admin)).status, 200);
  const y = at(await fixtures(), 1, 1);
  assert.notEqual(y.id, f1.id, "жаңа матч");
  assert.deepEqual([y.a_id, y.b_id, y.status], [g[2], g[5], "scheduled"]);
  assert.equal(audit("tournament.fixture_guild_replaced"), 1);
});

test("қайта ашу: нәтиже өшеді, ойналмаған келесі матч болдырылмайды; расталған келесі матч бұғаттайды", opts, async () => {
  const f1 = at(await fixtures(), 1, 1);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f1.id}/confirm`, { scoreA: 2, scoreB: 1 }, admin)).status, 200);
  let fx = await fixtures();
  const fin = at(fx, 2, 0);
  assert.deepEqual([fin.a_id, fin.b_id], [g[1], g[2]], "финал құрылды");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/reopen`, R, admin)).status, 409, "ойналмаған матч ашылмайды");
  const f0 = at(fx, 1, 0);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/reopen`, R, admin)).status, 200);
  fx = await fixtures();
  assert.equal(at(fx, 1, 0).status, "scheduled");
  assert.equal(at(fx, 2, 0), undefined, "финал болдырылмады");
  assert.equal(sql(`select count(*) from public.tournament_matches where technical`).out, "0", "техникалық нәтиже өшті");
  // Жеңімпаз ауысты: g3 жеңеді → жаңа финал g3 : g2
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/confirm`, { scoreA: 0, scoreB: 2 }, admin)).status, 200);
  fx = await fixtures();
  assert.deepEqual([at(fx, 2, 0).a_id, at(fx, 2, 0).b_id], [g[3], g[2]]);
  // Финал расталса, жартылай финалды ашуға болмайды
  const before = sql(`select count(*) from public.tournament_matches`).out;
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${at(fx, 2, 0).id}/confirm`, { scoreA: 1, scoreB: 0 }, admin)).status, 200);
  const st = sql(`select status from public.tournaments where id = '${t}'`).out;
  if (st === "ongoing") {
    assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/reopen`, R, admin)).status, 409, "финал расталған");
  } else {
    assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${f0.id}/reopen`, R, admin)).status, 409, "турнир аяқталды — ашылмайды");
  }
  assert.ok(Number(sql(`select count(*) from public.tournament_matches`).out) > Number(before));
  assert.equal(audit("tournament.fixture_reopened"), 1);
});
