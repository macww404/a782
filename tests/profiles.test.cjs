// Guild & Player Profiles (R9): профиль ашылуы, деректер, жеке деректер шықпауы, рөлдер мен Owner рұқсаты, сайт никімен синхрон.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_profiles_api_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const tgKey = ch => "IBX-" + ch.repeat(32);

let s, admin, A, B, gid, bId;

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
  A = await login("A"); B = await login("B"); // Telegram 111, 222
  gid = (await s.call("POST", "/api/admin/guilds", { slug: "prof-a", name: "PROF A", game: "Free Fire", leaderTelegramId: 111, leaderName: "LeadA" }, admin)).body.id;
  const app = (await s.call("POST", `/api/guilds/${gid}/apply`, { message: "hi" }, B)).body.application;
  assert.equal((await s.call("POST", `/api/guilds/applications/${app}/decide`, { approve: true }, A)).status, 200);
  bId = sql(`select id from public.accounts where telegram_id = 222`).out;
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("гильдия профилі: мүшеде ашық id бар, Telegram ID жоқ, орын/W-L қайтады", opts, async () => {
  const r = await s.call("GET", "/api/guilds/prof-a");
  assert.equal(r.status, 200);
  const m = r.body.guild.members;
  assert.equal(m.length, 2);
  assert.ok(m.every(x => /^[0-9a-f-]{36}$/.test(x.id)), "әр мүшеде ойыншы id");
  assert.deepEqual(m.map(x => x.role), ["leader", "member"]);
  assert.ok(!/telegram_id|"111"|"222"|legacy|email/.test(JSON.stringify(r.body)), "жеке деректер шықпайды");
  assert.ok(r.body.standing && r.body.standing.game_slug === "free-fire", "рейтинг күйі");
});

test("ойыншы профилі: ашылады, гильдия + рөл, 404 және қате id", opts, async () => {
  const r = await s.call("GET", `/api/players/${bId}`);
  assert.equal(r.status, 200);
  assert.equal(r.body.player.guilds[0].slug, "prof-a");
  assert.equal(r.body.player.guilds[0].role, "member");
  assert.equal(r.body.canEdit, false);
  assert.ok(!/telegram|legacy|email|"222"/.test(JSON.stringify(r.body)), "жеке деректер шықпайды");
  assert.equal((await s.call("GET", "/api/players/00000000-0000-4000-8000-000000000000")).status, 404);
  assert.equal((await s.call("GET", "/api/players/not-a-uuid")).status, 404, "маршрутқа сәйкес емес");
  // Басшы deputy етеді → профильде рөл жаңарады (бір дерекқор)
  assert.equal((await s.call("POST", `/api/guilds/${gid}/members/${bId}`, { action: "promote" }, A)).status, 200);
  assert.equal((await s.call("GET", `/api/players/${bId}`)).body.player.guilds[0].role, "deputy");
});

test("бір ойыншы — бір аккаунт, бір ойында бір гильдия", opts, async () => {
  await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("B") }); // қайта кіру
  assert.equal(sql(`select count(*) from public.accounts where telegram_id = 222`).out, "1");
  const g2 = (await s.call("POST", "/api/admin/guilds", { slug: "prof-b", name: "PROF B", game: "Free Fire", leaderTelegramId: 333, leaderName: "LeadB" }, admin)).body.id;
  assert.equal((await s.call("POST", `/api/guilds/${g2}/apply`, {}, B)).status, 409, "сол ойында екінші гильдия жоқ");
});

test("ойыншы атын түзету: тек Owner, себеп міндетті, аудит, сайт никімен синхрон", opts, async () => {
  const aId = sql(`select id from public.accounts where telegram_id = 111`).out;
  assert.equal((await s.call("PUT", `/api/admin/players/${bId}/name`, { name: "Hack", reason: "test" }, A)).status, 403, "басшы өзгерте алмайды");
  assert.equal((await s.call("PUT", `/api/admin/players/${bId}/name`, { name: "Hack", reason: "test" })).status, 403, "кірмеген");
  assert.equal((await s.call("PUT", `/api/admin/players/${bId}/name`, { name: "Valid" }, admin)).status, 400, "себепсіз");
  assert.equal((await s.call("PUT", `/api/admin/players/${bId}/name`, { name: "x".repeat(25), reason: "ұзын" }, admin)).status, 400, "24-тен ұзын");
  assert.equal((await s.call("PUT", `/api/admin/players/${aId}/name`, { name: "Arman", reason: "Owner түзетуі" }, admin)).status, 200);
  assert.equal((await s.call("GET", `/api/players/${aId}`)).body.player.name, "Arman");
  assert.equal(sql(`select count(*) from public.audit_log where action = 'player.rename' and entity_id = '${aId}'`).out, "1");
  assert.equal((await s.call("GET", "/api/me", undefined, A)).body.user.nick, "Arman", "сайт никі де жаңарды");
  await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("A") }); // қайта кіру ескі атты қайтармайды
  assert.equal((await s.call("GET", "/api/guilds/prof-a", undefined, A)).body.guild.members[0].name, "Arman");
});

test("SQL рұқсаты: anon/authenticated жаңа функцияларды шақыра алмайды", opts, async () => {
  for (const f of ["a782_player_profile(uuid)", "a782_admin_set_player_name(uuid, uuid, text, text)", "a782_public_avatar(uuid)"])
    for (const role of ["anon", "authenticated"])
      assert.equal(sql(`select has_function_privilege('${role}', 'public.${f}', 'execute')`).out, "f", `${role}: ${f}`);
});
