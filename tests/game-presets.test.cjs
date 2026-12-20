// Үш негізгі ойын (Free Fire, Standoff 2, Brawl Stars): ойын форматы, турнирдің команда өлшемі, Brawl Stars тегі профильде.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");
const presets = require("../lib/game-presets");

const DB = "a782_game_presets_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";

let s, admin, B;

test("баптаулар: үш ойын бірінші, ретімен; белгісіз ойын өзгермейді", () => {
  const out = presets.decorateGames([{ slug: "roblox" }, { slug: "brawl-stars" }, { slug: "minecraft" }, { slug: "free-fire" }, { slug: "standoff-2" }]);
  assert.deepEqual(out.map(g => g.slug), ["free-fire", "standoff-2", "brawl-stars", "roblox", "minecraft"]);
  assert.deepEqual(out.map(g => g.featured), [true, true, true, false, false]);
  assert.equal(out[3].roster, undefined, "басқа ойынға команда өлшемі қойылмайды");
  assert.deepEqual(presets.rosterDefaults("standoff-2"), { min: 5, max: 5, subs: 1 });
  assert.equal(presets.rosterDefaults("__proto__"), null, "объект прототипі ойын болып саналмайды");
  assert.equal(presets.rosterDefaults("unknown"), null);
  for (const [slug, ok, bad] of [["free-fire", "123456789", "12ab"], ["standoff-2", "7654321", "abc"], ["brawl-stars", "#2PPLQ8Y", "#ABCDEF"]]) {
    const re = new RegExp(presets.preset(slug).idPattern);
    assert.ok(re.test(ok), slug + " дұрыс ID"); assert.ok(!re.test(bad), slug + " қате ID");
  }
});

test.before(async () => {
  if (!ready) return;
  const dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  s = await start(dir, { SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  await s.call("POST", "/api/register", owner); await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  admin = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
  B = s.auth((await s.call("POST", "/api/telegram/login", { identifier: "x", key: "IBX-" + "B".repeat(32) })).body.token);
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

const roster = slug => sql(`select roster_min || '/' || roster_max || '/' || substitutes_max from public.tournaments where slug = '${slug}'`).out;
const mk = (slug, game, extra = {}) => s.call("POST", "/api/admin/tournaments", { slug, title: slug.toUpperCase(), game, startsAt: "2031-03-01T10:00:00Z", maxGuilds: 8, ...extra }, admin);

test("турнир: команда өлшемі жазылмаса — ойынның өз форматы", opts, async () => {
  assert.equal((await mk("ff-cup", "free-fire")).status, 200);
  assert.equal((await mk("so-cup", "standoff-2")).status, 200);
  assert.equal((await mk("bs-cup", "brawl-stars")).status, 200);
  assert.equal((await mk("rb-cup", "roblox")).status, 200);
  assert.equal(roster("ff-cup"), "4/4/2");
  assert.equal(roster("so-cup"), "5/5/1");
  assert.equal(roster("bs-cup"), "3/3/1");
  assert.equal(roster("rb-cup"), "1/5/2", "баптауы жоқ ойында бұрынғыдай");
});

test("турнир: админ жазған өлшем сақталады; қате өлшем қабылданбайды", opts, async () => {
  assert.equal((await mk("ff-duo", "free-fire", { rosterMin: 2, rosterMax: 2, substitutesMax: 0 })).status, 200);
  assert.equal(roster("ff-duo"), "2/2/0");
  assert.equal((await mk("ff-big", "free-fire", { rosterMax: 6 })).status, 200);
  assert.equal(roster("ff-big"), "4/6/2", "тек ең көбі жазылса, ең азы ойыннан");
  assert.equal((await mk("ff-bad", "free-fire", { rosterMin: 5, rosterMax: 3 })).status, 400);
});

test("профиль: Brawl Stars тегі сақталады, ескі клиент жібермесе өшпейді", opts, async () => {
  assert.equal((await s.call("PUT", "/api/me", { nick: "Bek", ff: "123456789", so2: "7654321", bs: "#2PPLQ8Y" }, B)).status, 200);
  let me = (await s.call("GET", "/api/me", undefined, B)).body.user;
  assert.equal(me.bs, "#2PPLQ8Y");
  assert.equal((await s.call("PUT", "/api/me", { nick: "Bek", ff: "123456789", so2: "7654321" }, B)).status, 200);
  me = (await s.call("GET", "/api/me", undefined, B)).body.user;
  assert.equal(me.bs, "#2PPLQ8Y", "bs өрісі жоқ сұраныс тегті өшірмейді");
  assert.equal((await s.call("PUT", "/api/me", { nick: "Bek", bs: "" }, B)).status, 200);
  assert.equal((await s.call("GET", "/api/me", undefined, B)).body.user.bs, "", "бос жол тегті өшіреді");
});
