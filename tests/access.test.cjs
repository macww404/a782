// Рөлдер матрицасы: Owner, басшы, орынбасар, мүше, гильдиясыз тіркелген, тіркелмеген (анонім).
// Әр маңызды API сұранысы нақты SQL арқылы тексеріледі.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_access_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const tgKey = ch => "IBX-" + ch.repeat(32);

let s, R = {}, ga, gb, cup, fx;
const ROLES = ["owner", "leader", "deputy", "member", "outsider", "anon"];
const DENY = [401, 403];

test.before(async () => {
  if (!ready) return;
  const dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  s = await start(dir, { SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  await s.call("POST", "/api/register", owner); await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  R.owner = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
  const login = async ch => s.auth((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey(ch) })).body.token);
  R.leader = await login("A"); R.deputy = await login("B"); R.member = await login("C"); R.outsider = await login("D"); R.other = await login("E");
  R.anon = {};
  const mk = async (slug, tg) => (await s.call("POST", "/api/admin/guilds", { slug, name: slug.toUpperCase(), game: "Free Fire", leaderTelegramId: tg, leaderName: "L" + tg }, R.owner)).body.id;
  ga = await mk("acc-a", 111); gb = await mk("acc-b", 555);
  for (const who of ["deputy", "member"]) {
    const app = (await s.call("POST", `/api/guilds/${ga}/apply`, { message: "" }, R[who])).body.application;
    assert.equal((await s.call("POST", `/api/guilds/applications/${app}/decide`, { approve: true }, R.leader)).status, 200);
  }
  const acc = tg => sql(`select id from public.accounts where telegram_id = ${tg}`).out;
  assert.equal((await s.call("POST", `/api/guilds/${ga}/members/${acc(222)}`, { action: "promote" }, R.leader)).status, 200, "орынбасар тағайындалды");
  R.acc = acc;
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

// Бір сұранысты барлық рөлмен жіберіп, күтілген нәтижемен салыстырады (true = 2xx, false = 401/403)
async function matrix(label, method, path, body, allowed) {
  const got = {};
  for (const r of ROLES) got[r] = (await s.call(method, path, typeof body === "function" ? body(r) : body, R[r])).status;
  for (const r of ROLES) {
    if (allowed.includes(r)) assert.ok(got[r] >= 200 && got[r] < 300, `${label}: ${r} рұқсат етілуі керек (${got[r]})`);
    else assert.ok(DENY.includes(got[r]), `${label}: ${r} тыйым салынуы керек (${got[r]})`);
  }
  return got;
}

test("жария бет: бәріне ашық, «Басқару» тек Owner мен басшыға", opts, async () => {
  for (const r of ROLES) {
    const v = await s.call("GET", "/api/guilds/acc-a", undefined, R[r]);
    assert.equal(v.status, 200, r);
    assert.equal(v.body.canManage, ["owner", "leader"].includes(r), `canManage: ${r}`);
    assert.ok(!JSON.stringify(v.body).includes('"telegram_id"'), "Telegram ID жария емес");
  }
});

test("гильдияны басқару: тек Owner мен өз басшысы (орынбасар, мүше, бөгде, анонім — жоқ)", opts, async () => {
  await matrix("manage", "GET", `/api/guilds/${ga}/manage`, undefined, ["owner", "leader"]);
  await matrix("profile", "PUT", `/api/guilds/${ga}/profile`, { name: "ACC-A", description: "test" }, ["owner", "leader"]);
  await matrix("logo delete", "DELETE", `/api/guilds/${ga}/media/logo`, undefined, ["owner", "leader"]);
  const got = {};
  for (const r of ["deputy", "member", "outsider", "anon"]) got[r] = (await s.call("POST", `/api/guilds/${ga}/members/${R.acc(333)}`, { action: "remove", reason: "x" }, R[r])).status;
  assert.ok(Object.values(got).every(x => DENY.includes(x)), "мүше шығару: " + JSON.stringify(got));
  for (const r of ["deputy", "member", "outsider", "anon"])
    assert.ok(DENY.includes((await s.call("POST", `/api/guilds/${ga}/transfer`, { accountId: R.acc(333), reason: "басып алу" }, R[r])).status), "басшылық: " + r + " " + JSON.stringify(await s.call("POST", `/api/guilds/${ga}/transfer`, { accountId: R.acc(333), reason: "басып алу" }, R[r])));
  assert.equal(sql(`select account_id from public.guild_members where guild_id = '${ga}' and role = 'leader'`).out, R.acc(111), "басшы өзгермеді");
});

test("басшы басқа гильдияны басқара алмайды", opts, async () => {
  assert.equal((await s.call("GET", `/api/guilds/${gb}/manage`, undefined, R.leader)).status, 403);
  assert.equal((await s.call("PUT", `/api/guilds/${gb}/profile`, { name: "HACK", description: "" }, R.leader)).status, 403);
  assert.equal((await s.call("POST", `/api/guilds/${gb}/members/${R.acc(555)}`, { action: "remove", reason: "x" }, R.leader)).status, 403);
});

test("тек Owner: гильдия құру, мәртебе, басшы құқықтары, турнир, рейтинг формуласы", opts, async () => {
  let n = 0;
  await matrix("create guild", "POST", "/api/admin/guilds", r => ({ slug: "acc-new-" + (n++), name: "NEW " + n, game: "Free Fire", leaderTelegramId: 999000 + n, leaderName: "N" }), ["owner"]);
  await matrix("leader perms", "POST", `/api/admin/guilds/${ga}/leader-permissions`, { perms: ["tournaments", "match_reports", "edit_description"] }, ["owner"]);
  await matrix("admin guild list", "GET", "/api/admin/guilds", undefined, ["owner"]);
  let k = 0;
  await matrix("create tournament", "POST", "/api/admin/tournaments", () => ({ slug: "acc-cup-" + (k++), title: "Acc Cup", game: "free-fire", startsAt: "2031-03-01T10:00:00Z", maxGuilds: 8 }), ["owner"]);
  cup = sql(`select id from public.tournaments where slug = 'acc-cup-0'`).out;
  await matrix("tournament status", "POST", `/api/admin/tournaments/${cup}/status`, { status: "registration" }, ["owner"]);
});

test("турнир: тіркелу тек басшыға, нәтижені тек Owner растайды, дәлел жария емес", opts, async () => {
  const reg = {};
  for (const r of ["deputy", "member", "outsider", "anon"]) reg[r] = (await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: ga }, R[r])).status;
  assert.ok(Object.values(reg).every(x => DENY.includes(x)), "тіркелу: " + JSON.stringify(reg));
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: ga }, R.leader)).status, 200, "басшы тіркеледі");
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: gb }, R.leader)).status, 403, "бөтен гильдияны тіркемейді");
  assert.equal((await s.call("POST", `/api/tournaments/${cup}/register`, { guildId: gb }, R.other)).status, 200);
  const regs = (await s.call("GET", `/api/admin/tournaments?game=free-fire`, undefined, R.owner)).body.tournaments.find(t => t.id === cup).registrations;
  for (const x of regs) assert.equal((await s.call("POST", `/api/admin/tournaments/registrations/${x.id}/decide`, { approve: true }, R.leader)).status, 403, "басшы өтінім қабылдамайды");
  for (const x of regs) assert.equal((await s.call("POST", `/api/admin/tournaments/registrations/${x.id}/decide`, { approve: true }, R.owner)).status, 200);
  await s.call("POST", `/api/admin/tournaments/${cup}/status`, { status: "ongoing" }, R.owner);
  await matrix("create fixture", "POST", `/api/admin/tournaments/${cup}/fixtures`, { guildA: ga, guildB: gb, round: "1", at: "2031-03-01T12:00:00Z" }, ["owner"]);
  fx = JSON.parse(sql(`select to_jsonb(array_agg(id order by created_at)) from public.tournament_fixtures`).out)[0];
  const rep = {};
  for (const r of ["deputy", "member", "outsider", "anon"]) rep[r] = (await s.call("POST", `/api/tournaments/fixtures/${fx}/report`, { guildId: ga, scoreA: 9, scoreB: 0, proofUrl: "https://proof.example/x.png" }, R[r])).status;
  assert.ok(Object.values(rep).every(x => DENY.includes(x)), "есеп: " + JSON.stringify(rep));
  assert.equal((await s.call("POST", `/api/tournaments/fixtures/${fx}/report`, { guildId: ga, scoreA: 2, scoreB: 1, proofUrl: "https://proof.example/a.png" }, R.leader)).status, 200);
  const conf = {};
  for (const r of ["leader", "deputy", "member", "outsider", "anon"]) conf[r] = (await s.call("POST", `/api/admin/tournaments/fixtures/${fx}/confirm`, { scoreA: 2, scoreB: 1 }, R[r])).status;
  assert.ok(Object.values(conf).every(x => DENY.includes(x)), "растау: " + JSON.stringify(conf));
  const pub = JSON.stringify((await s.call("GET", `/api/tournaments/acc-cup-0`, undefined, R.outsider)).body);
  assert.ok(!pub.includes("proof.example"), "дәлел сілтемесі жария емес");
  await matrix("admin fixtures view", "GET", `/api/admin/tournaments/${cup}/fixtures`, undefined, ["owner"]);
  await matrix("reschedule", "PUT", `/api/admin/tournaments/fixtures/${fx}/time`, { at: "2031-03-02T12:00:00Z" }, ["owner"]);
  await matrix("confirm", "POST", `/api/admin/tournaments/fixtures/${fx}/confirm`, { scoreA: 2, scoreB: 1 }, ["owner"]);
});

test("тіркелмеген пайдаланушы ештеңе өзгерте алмайды", opts, async () => {
  for (const [m, p, b] of [["POST", `/api/guilds/${ga}/apply`, { message: "" }], ["GET", "/api/guilds/mine"], ["POST", `/api/tournaments/fixtures/${fx}/time-request`, { guildId: ga, at: "2031-05-01T10:00:00Z", reason: "abc" }]])
    assert.ok(DENY.includes((await s.call(m, p, b, R.anon)).status), p);
  assert.equal((await s.call("POST", `/api/guilds/${gb}/apply`, { message: "hi" }, R.outsider)).status, 200, "тіркелген адам өтінім бере алады");
});
