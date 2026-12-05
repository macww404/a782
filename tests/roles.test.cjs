// Басқару рөлдері: басшы құқықтары, басшы ауысқанда ескі сессия, матч кестесі, басшының есебі және Owner растауы.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_roles_api_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const tgKey = ch => "IBX-" + ch.repeat(32);

let s, admin, A, B, C, ffa, ffb, cup, fx;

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
  A = await login("A"); B = await login("B"); C = await login("C"); // Telegram 111, 222, 333
  const mk = async (slug, tg) => (await s.call("POST", "/api/admin/guilds", { slug, name: slug.toUpperCase(), game: "Free Fire", leaderTelegramId: tg, leaderName: "L" + tg }, admin)).body.id;
  ffa = await mk("role-a", 111); ffb = await mk("role-b", 222);
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("басшы құқықтары: Owner жеке өшіреді, сервер әр сұраныста тексереді", opts, async () => {
  let v = (await s.call("GET", `/api/guilds/${ffa}/manage`, undefined, A)).body;
  assert.equal(v.permissions.perms.length, 11, "әдепкі — барлық құқық");
  assert.equal((await s.call("POST", `/api/admin/guilds/${ffa}/leader-permissions`, { perms: ["tournaments"] }, A)).status, 403, "басшы өз құқығын өзгерте алмайды");
  assert.equal((await s.call("POST", `/api/admin/guilds/${ffa}/leader-permissions`, { perms: ["rating_points"] }, admin)).status, 400, "белгісіз құқық");
  assert.equal((await s.call("POST", `/api/admin/guilds/${ffa}/leader-permissions`, { perms: ["tournaments", "match_reports"] }, admin)).status, 200);
  v = (await s.call("GET", `/api/guilds/${ffa}/manage`, undefined, A)).body;
  assert.deepEqual(v.permissions.perms, ["match_reports", "tournaments"]);
  assert.equal((await s.call("PUT", `/api/guilds/${ffa}/profile`, { name: "ROLE-A", description: "жаңа" }, A)).status, 403, "сипаттама құқығы өшірілген");
  assert.equal((await s.call("PUT", `/api/guilds/${ffb}/profile`, { name: "ROLE-B", description: "бөтен" }, A)).status, 403, "басқа гильдия");
  assert.equal((await s.call("PUT", `/api/guilds/${ffb}/profile`, { name: "ROLE-B", description: "өз гильдиям" }, B)).status, 200);
  assert.equal(sql(`select count(*) from public.audit_log where action = 'guild.leader_permissions'`).out, "1");
});

test("басшы ауысқанда ескі басшының сессиясы басқара алмайды", opts, async () => {
  // C ff-a гильдиясына кіріп, Owner оны басшы етеді
  const app = (await s.call("POST", `/api/guilds/${ffa}/apply`, { message: "hi" }, C)).body.application;
  assert.equal((await s.call("POST", `/api/guilds/applications/${app}/decide`, { approve: true }, admin)).status, 200);
  const cId = sql(`select id from public.accounts where telegram_id = 333`).out;
  assert.equal((await s.call("POST", `/api/guilds/${ffa}/transfer`, { accountId: cId, reason: "Owner шешімі" }, admin)).status, 200);
  assert.equal((await s.call("GET", `/api/guilds/${ffa}/manage`, undefined, A)).status, 403, "ескі сессия");
  assert.equal((await s.call("PUT", `/api/guilds/${ffa}/profile`, { name: "ROLE-A", description: "x" }, A)).status, 403);
  const v = (await s.call("GET", `/api/guilds/${ffa}/manage`, undefined, C)).body;
  assert.deepEqual(v.permissions.perms, ["match_reports", "tournaments"], "шектеу гильдия басшылығымен бірге ауысады (балама аккаунтпен айналып өту жоқ)");
  assert.equal((await s.call("PUT", `/api/guilds/${ffa}/profile`, { name: "ROLE-A", description: "y" }, C)).status, 403, "жаңа басшыда да сипаттама құқығы жоқ");
  const mine = (await s.call("GET", "/api/guilds/mine", undefined, C)).body.guilds;
  assert.ok(mine.some(g => g.slug === "role-a" && g.role === "leader"), "«Менің гильдиям» бірден жаңарды");
});

test("матч кестесі: басшы нәтиже мен дәлел жібереді, тек Owner растайды", opts, async () => {
  const c = await s.call("POST", "/api/admin/tournaments", { slug: "role-cup", title: "Role Cup", game: "free-fire", startsAt: "2031-01-01T10:00:00Z", maxGuilds: 4 }, admin);
  cup = c.body.id;
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/status`, { status: "registration" }, admin)).status, 200);
  for (const g of [ffa, ffb]) assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/guilds`, { guildId: g }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/status`, { status: "ongoing" }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${cup}/fixtures`, { guildA: ffa, guildB: ffb, round: "1", at: "2031-01-01T12:00:00Z" }, B)).status, 403);
  const f = await s.call("POST", `/api/admin/tournaments/${cup}/fixtures`, { guildA: ffa, guildB: ffb, round: "1-тур", at: "2031-01-01T12:00:00Z" }, admin);
  assert.equal(f.status, 200); fx = f.body.id;
  assert.equal(sql(`select count(*) from public.a782_notifications where kind = 'fixture.new'`).out, "2", "екі басшыға хабар");
  const det = (await s.call("GET", "/api/tournaments/role-cup", undefined, B)).body.tournament;
  assert.equal(det.fixtures.length, 1); assert.equal(det.fixtures[0].mine, ffb);
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fx}/report`, { guildId: ffb, scoreA: 1, scoreB: 2, proofUrl: "http://x.example/p.png" }, B)).status, 400, "тек https");
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fx}/report`, { guildId: ffa, scoreA: 9, scoreB: 0, proofUrl: "https://x.example/p.png" }, A)).status, 403, "ескі басшы");
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fx}/report`, { guildId: ffb, scoreA: 1, scoreB: 2, proofUrl: "https://proof.example/p.png" }, B)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fx}/confirm`, { scoreA: 1, scoreB: 2 }, B)).status, 403, "басшы растай алмайды");
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fx}/time-request`, { guildId: ffb, at: "2031-01-02T12:00:00Z", reason: "Ойыншы жоқ" }, B)).status, 200);
  const af = (await s.call("GET", `/api/admin/tournaments/${cup}/fixtures`, undefined, admin)).body.fixtures[0];
  assert.equal(af.reports[0].proof_url, "https://proof.example/p.png"); assert.equal(af.time_requests[0].status, "pending");
  assert.equal((await s.call("POST", `/api/admin/tournaments/time-requests/${af.time_requests[0].id}/decide`, { approve: true }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fx}/confirm`, { scoreA: 1, scoreB: 2 }, admin)).status, 200);
  const pub = (await s.call("GET", "/api/tournaments/role-cup")).body.tournament;
  assert.deepEqual([pub.fixtures[0].status, pub.fixtures[0].score_a, pub.fixtures[0].score_b], ["confirmed", 1, 2]);
  assert.ok(!JSON.stringify(pub).includes("proof.example"), "дәлел сілтемесі жария емес");
  assert.ok(pub.fixtures[0].at.startsWith("2031-01-02"), "уақыт өзгерді");
  assert.deepEqual(pub.standings.map(x => [x.slug, x.wins]), [["role-b", 1], ["role-a", 0]]);
});

test("плей-офф торы: тек Owner құрады, жеңімпаз келесі турға өтеді", opts, async () => {
  const mk = async (slug, tg) => (await s.call("POST", "/api/admin/guilds", { slug, name: slug.toUpperCase(), game: "Free Fire", leaderTelegramId: tg, leaderName: "L" + tg }, admin)).body.id;
  const g3 = await mk("role-c", 444), g4 = await mk("role-d", 555);
  const t = (await s.call("POST", "/api/admin/tournaments", { slug: "role-po", title: "Role PO", game: "free-fire", startsAt: "2031-02-01T10:00:00Z", maxGuilds: 8 }, admin)).body.id;
  await s.call("POST", `/api/admin/tournaments/${t}/status`, { status: "registration" }, admin);
  for (const g of [ffa, ffb, g3, g4]) assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/guilds`, { guildId: g }, admin)).status, 200);
  await s.call("POST", `/api/admin/tournaments/${t}/status`, { status: "ongoing" }, admin);
  const order = [ffa, ffb, g3, g4];
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/bracket`, { guilds: order, firstAt: "2031-02-01T12:00:00Z", gapMinutes: 30 }, B)).status, 403, "басшы тор құра алмайды");
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/bracket`, { guilds: order.slice(0, 3), gapMinutes: 30 }, admin)).status, 400);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/bracket`, { guilds: ["x", ffb, g3, g4] }, admin)).status, 400);
  const c = await s.call("POST", `/api/admin/tournaments/${t}/bracket`, { guilds: order, firstAt: "2031-02-01T12:00:00Z", gapMinutes: 30 }, admin);
  assert.equal(c.status, 200); assert.equal(c.body.size, 4);
  let fx = (await s.call("GET", "/api/tournaments/role-po")).body.tournament.fixtures;
  assert.deepEqual(fx.map(f => [f.br, f.bs, f.bracket_size, f.round]), [[1, 0, 4, "1/2 финал"], [1, 1, 4, "1/2 финал"]]);
  assert.equal(Date.parse(fx[1].at) - Date.parse(fx[0].at), 30 * 60e3, "аралық 30 минут");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fx[0].id}/confirm`, { scoreA: 1, scoreB: 1 }, admin)).status, 400, "тең нәтиже жоқ");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fx[0].id}/cancel`, {}, admin)).status, 409, "тордағы матч болдырылмайды");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fx[0].id}/confirm`, { scoreA: 0, scoreB: 2 }, admin)).status, 200);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fx[1].id}/confirm`, { scoreA: 3, scoreB: 1 }, admin)).status, 200);
  fx = (await s.call("GET", "/api/tournaments/role-po")).body.tournament.fixtures;
  const fin = fx.find(f => f.br === 2);
  assert.deepEqual([fin.bs, fin.round, fin.a.slug, fin.b.slug, fin.at], [0, "Финал", "role-b", "role-c", null]);
  assert.equal((await s.call("PUT", `/api/admin/tournaments/fixtures/${fin.id}/time`, { at: "2031-02-02T15:00:00Z" }, admin)).status, 200, "Owner финал уақытын қояды");
});

test("расталған нәтижені түзету: тек Owner, себеп міндетті, журналда", opts, async () => {
  const fin = (await s.call("GET", "/api/tournaments/role-po")).body.tournament.fixtures.find(f => f.br === 1 && f.bs === 0);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/correct`, { scoreA: 2, scoreB: 0, reason: "қате" }, B)).status, 403, "басшы түзете алмайды");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/correct`, { scoreA: 2, scoreB: 0 }, admin)).status, 400, "себепсіз");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/correct`, { scoreA: 1, scoreB: 3, reason: "скриншот бойынша" }, admin)).status, 200, "жеңімпаз өзгермейді, тек есеп");
  const f2 = (await s.call("GET", "/api/tournaments/role-po")).body.tournament.fixtures.find(f => f.id === fin.id);
  assert.deepEqual([f2.score_a, f2.score_b], [1, 3]);
  assert.equal(sql(`select count(*) from public.audit_log where action = 'tournament.fixture_corrected'`).out, "1");
});

test("жалған нәтижеден қорғау: тәуелсіз есеп, дау, дәлел, Owner шешімі, жаза", opts, async () => {
  const D = s.auth((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("D") })).body.token); // role-c басшысы (444)
  const get = async who => (await s.call("GET", "/api/tournaments/role-po", undefined, who)).body.tournament.fixtures.find(f => f.br === 2);
  let fin = await get(B);
  assert.equal(fin.require_video, true, "финалда видео әдепкіде міндетті");
  const rep = (who, g, a, b, kind, url) => s.call("POST", `/api/tournaments/fixtures/${fin.id}/report`, { guildId: g, scoreA: a, scoreB: b, proofUrl: url, proofKind: kind }, who);
  const gc = sql(`select id from public.guilds where slug = 'role-c'`).out;
  assert.equal((await rep(B, ffb, 2, 0, "screenshot", "https://example.com/f1.png")).status, 400, "финалға скриншот жеткіліксіз");
  assert.equal((await rep(B, ffb, 2, 0, "video", "https://example.com/f1.mp4")).status, 200);
  assert.equal((await rep(D, gc, 1, 2, "stream", "https://example.com/vod")).status, 200, "қарсылас тәуелсіз жібереді");
  fin = await get(B);
  assert.equal(fin.review, "disputed");
  assert.equal(fin.my_report.proof_kind, "video");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/confirm`, { scoreA: 2, scoreB: 0 }, admin)).status, 409, "даулы матч тікелей расталмайды");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/resolve`, { decision: "approve", scoreA: 2, scoreB: 0 }, admin)).status, 400, "себепсіз шешім жоқ");
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/resolve`, { decision: "approve", scoreA: 2, scoreB: 0, reason: "өзім" }, B)).status, 403, "басшы шешпейді");
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fin.id}/evidence`, { guildId: gc, url: "https://example.com/full.mp4", kind: "video", note: "толық" }, D)).status, 200);
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fin.id}/evidence`, { guildId: ffa, url: "https://example.com/x.png", kind: "video" }, A)).status, 403, "бөтен гильдия");
  const q = (await s.call("GET", "/api/admin/tournaments/review-queue", undefined, admin)).body.queue;
  const item = q.find(x => x.id === fin.id);
  assert.equal(item.review, "disputed"); assert.equal(item.reports.length, 2); assert.equal(item.evidence.length, 1);
  assert.equal((await s.call("GET", "/api/admin/tournaments/review-queue", undefined, B)).status, 403);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/resolve`, { decision: "request_evidence", reason: "Соңғы раундтың толық видеосы" }, admin)).status, 200);
  fin = await get(B);
  assert.equal(fin.review, "evidence_requested"); assert.equal(fin.review_note, "Соңғы раундтың толық видеосы");
  assert.equal((await get(undefined)).review_note, null, "Owner ескертпесі тек қатысушыларға");
  const t = sql(`select id from public.tournaments where slug = 'role-po'`).out;
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/sanctions`, { guildId: gc, kind: "warning", reason: "x" }, admin)).status, 400);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/sanctions`, { guildId: gc, kind: "warning", reason: "Стрим жазбасы басқа матчтікі" }, B)).status, 403);
  assert.equal((await s.call("POST", `/api/admin/tournaments/${t}/sanctions`, { guildId: gc, kind: "warning", reason: "Стрим жазбасы басқа матчтікі", fixtureId: fin.id }, admin)).status, 200);
  assert.equal((await s.call("GET", `/api/admin/tournaments/${t}/sanctions`, undefined, admin)).body.sanctions.length, 1);
  assert.equal((await s.call("POST", `/api/admin/tournaments/fixtures/${fin.id}/resolve`, { decision: "approve", scoreA: 2, scoreB: 0, reason: "Видео 2:0 жеңісін көрсетеді" }, admin)).status, 200);
  fin = await get(B);
  assert.deepEqual([fin.status, fin.score_a, fin.score_b], ["confirmed", 2, 0]);
  const upd = sql(`update public.fixture_reports set score_a = 9 where fixture_id = '${fin.id}'`);
  assert.ok(upd.error && /өзгертілмейді/.test(upd.error.message), "есеп өзгертілмейді");
  const del = sql(`delete from public.fixture_evidence where fixture_id = '${fin.id}'`);
  assert.ok(del.error && /өшірілмейді/.test(del.error.message), "дәлел өшірілмейді");
  assert.equal(sql(`select count(*) from public.audit_log where action in ('fixture.review', 'tournament.sanction', 'fixture.evidence')`).out, "4");
});
