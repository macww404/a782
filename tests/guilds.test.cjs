// Гильдия API: нақты SQL функциялары жергілікті PostgreSQL-де орындалады (supabase/tests/local).
// PostgreSQL жоқ болса, тесттер «skipped» болып белгіленеді (өтті деп есептелмейді).
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const zlib = require("zlib");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_guild_api_test";
const ready = pg.setupDb(DB, ROOT); // PostgreSQL жоқ → false (skip); миграция қатесі → тест файлы құлайды
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const SUPA = "https://abcdefghijklmnopqrst.supabase.co"; // нақты Supabase форматы (20 таңбалы ref)
if (ready) sql(`insert into public.a782_settings (key, value) values ('storage_origin', '${SUPA}')`);
const tgKey = ch => "IBX-" + ch.repeat(32);

function png(w, h) {
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type), data]); const crc = Buffer.alloc(4); crc.writeUInt32BE(zlib.crc32(td) >>> 0);
    return Buffer.concat([len, td, crc]);
  };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  const raw = Buffer.alloc((w * 3 + 1) * h);
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk("IHDR", ihdr), chunk("IDAT", zlib.deflateSync(raw)), chunk("IEND", Buffer.alloc(0))]);
}

let s, dir, admin, A, B, C, plain, guildId;
const storage = () => fs.existsSync(path.join(dir, "storage.json")) ? Object.keys(JSON.parse(fs.readFileSync(path.join(dir, "storage.json")))) : [];
async function upload(token, gid, kind, buf, extra = {}) {
  const res = await fetch(s.base + `/api/guilds/${gid}/media/${kind}`, { method: "PUT", headers: { "Content-Type": "image/png", ...s.auth(token), ...extra }, body: buf });
  return { status: res.status, body: await res.json().catch(() => null) };
}

test.before(async () => {
  if (!ready) return;
  dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  s = await start(dir, { SUPABASE_URL: SUPA, PG_TEST_DB: DB }); // иесі ADMIN_EMAIL қосылмай тұрып тіркеледі (сайт ережесі)
  await s.call("POST", "/api/register", owner); await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  admin = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
  const login = async ch => (await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey(ch) })).body.token;
  A = await login("A"); B = await login("B"); C = await login("C"); // Telegram 111, 222, 333
  plain = (await s.call("POST", "/api/register", { email: "plain@example.com", password: "plain-pass-1", nick: "Plain" })).body.token;
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("каталог ашық: бос, кейін иесі құрған гильдия көрінеді; фильтр мен іздеу; Telegram ID жоқ", opts, async () => {
  const empty = await s.call("GET", "/api/guilds");
  assert.deepEqual(empty.body.guilds, []); assert.equal(empty.body.game.slug, "free-fire", "әдепкі бөлім — Free Fire");
  // Негізгі үш ойын (lib/game-presets.js) бірінші, қалғаны дерекқордағы ретімен
  assert.deepEqual(empty.body.games.map(g => g.slug), ["free-fire", "standoff-2", "brawl-stars", "roblox", "minecraft", "clash-of-clans"]);
  assert.deepEqual(empty.body.games.filter(g => g.featured).map(g => [g.slug, g.roster.min, g.roster.max, g.roster.subs]),
    [["free-fire", 4, 4, 2], ["standoff-2", 5, 5, 1], ["brawl-stars", 3, 3, 1]]);
  assert.equal((await s.call("POST", "/api/admin/guild-games", { slug: "free-fire", name: "Free Fire" }, admin)).status, 409, "негізгі ойын бұрыннан бар");
  assert.equal((await s.call("POST", "/api/admin/guild-games", { slug: "test-game", name: "Test Game", sortOrder: 900 }, admin)).status, 200, "жаңа ойын архитектураны өзгертпей қосылады");
  const r = await s.call("POST", "/api/admin/guilds", { slug: "alpha-squad", name: "Alpha Squad", game: "Free Fire", leaderTelegramId: 111, leaderName: "Leader A", accentColor: "#E11D48" }, admin);
  assert.equal(r.status, 200); guildId = r.body.id;
  await s.call("POST", "/api/admin/guilds", { slug: "beta-team", name: "Beta Team", game: "Standoff 2", leaderTelegramId: 333, leaderName: "Leader C" }, admin);
  const all = await s.call("GET", "/api/guilds");
  assert.deepEqual(all.body.guilds.map(g => g.slug), ["alpha-squad"], "әдепкі каталогта тек Free Fire гильдиялары");
  assert.deepEqual((await s.call("GET", "/api/games/standoff-2/guilds")).body.guilds.map(g => g.slug), ["beta-team"]);
  assert.deepEqual((await s.call("GET", "/api/guilds?game=standoff-2&q=beta")).body.guilds.map(g => g.slug), ["beta-team"]);
  assert.deepEqual((await s.call("GET", "/api/guilds?q=beta")).body.guilds, [], "іздеу басқа ойынға өтпейді");
  assert.equal((await s.call("GET", "/api/games/no-such/guilds")).status, 404);
  assert.equal((await s.call("GET", "/api/games/test-game/guilds")).status, 200);
  const prof = await s.call("GET", "/api/guilds/alpha-squad");
  assert.equal(prof.status, 200);
  assert.ok(!/"111"|:111[,}]/.test(all.text + prof.text), "ашық жауаптарда Telegram ID жоқ");
  assert.equal((await s.call("GET", "/api/guilds/nope-guild")).status, 404);
});

test("админ маршруттары: PIN-сіз иесі де, клиент жіберген owner/actor_kind де құқық бермейді", opts, async () => {
  for (const h of [s.auth(A), { ...s.auth(A), "x-admin-token": "forged" }, {}]) {
    assert.equal((await s.call("GET", "/api/admin/guilds", undefined, h)).status, 403);
    assert.equal((await s.call("POST", "/api/admin/guilds", { slug: "hack-guild", name: "Hack", game: "Free Fire", leaderTelegramId: 222, actor_kind: "owner", owner: true }, h)).status, 403);
  }
  const list = await s.call("GET", "/api/admin/guilds", undefined, admin);
  assert.equal(list.status, 200); assert.ok(list.text.includes("111"), "иесінің тізімінде басшының Telegram ID-і бар");
});

test("басшы өз гильдиясын өзгертеді; бөтен адам 403; клиент жіберген actor_kind/account_id ескерілмейді", opts, async () => {
  const body = { name: "Alpha Squad Pro", description: "<script>alert(1)</script>", telegramUrl: "https://t.me/alpha", accentColor: "#22C55E" };
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, body, s.auth(A))).status, 200);
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, { ...body, actor_kind: "owner", account_id: "x", owner: true }, s.auth(B))).status, 403);
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, body, s.auth(C))).status, 403, "басқа гильдияның басшысы");
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, body)).status, 401);
  const prof = await s.call("GET", "/api/guilds/alpha-squad");
  assert.equal(prof.body.guild.name, "Alpha Squad Pro");
  assert.equal(prof.body.guild.description, body.description, "мәтін ретінде сақталады, бет esc() арқылы көрсетеді");
  assert.match(prof.headers.get("content-type"), /application\/json/);
});

test("енгізу тексерісі: қате UUID, түс, Telegram сілтемесі, атау", opts, async () => {
  assert.equal((await s.call("PUT", "/api/guilds/not-a-uuid/profile", { name: "Abc" }, s.auth(A))).status, 400);
  for (const bad of [{ name: "Ok name", accentColor: "red" }, { name: "Ok name", telegramUrl: "javascript:alert(1)" }, { name: "Ok name", telegramUrl: "https://evil.com/x" }, { name: "x" }])
    assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, bad, s.auth(A))).status, 400, JSON.stringify(bad));
});

test("өтінім: Telegram-сыз 403, кірмеген 401; B өтінім береді, басшы қабылдайды; B өзі қабылдай алмайды", opts, async () => {
  assert.equal((await s.call("POST", `/api/guilds/${guildId}/apply`, {}, s.auth(plain))).status, 403);
  assert.equal((await s.call("POST", `/api/guilds/${guildId}/apply`, {})).status, 401);
  assert.equal((await s.call("POST", `/api/guilds/${guildId}/apply`, { message: "Сәлем" }, s.auth(B))).status, 200);
  assert.equal((await s.call("POST", `/api/guilds/${guildId}/apply`, {}, s.auth(B))).status, 409, "қайталанған өтінім");
  assert.equal((await s.call("GET", `/api/guilds/${guildId}/manage`, undefined, s.auth(B))).status, 403);
  const view = await s.call("GET", `/api/guilds/${guildId}/manage`, undefined, s.auth(A));
  const app = view.body.applications[0];
  assert.equal((await s.call("POST", `/api/guilds/applications/${app.id}/decide`, { approve: true }, s.auth(B))).status, 403);
  assert.equal((await s.call("POST", `/api/guilds/applications/${app.id}/decide`, { approve: "yes" }, s.auth(A))).status, 400);
  assert.equal((await s.call("POST", `/api/guilds/applications/${app.id}/decide`, { approve: true }, s.auth(A))).status, 200);
  const mine = await s.call("GET", "/api/guilds/mine", undefined, s.auth(B));
  assert.equal(mine.body.guilds[0].slug, "alpha-squad"); assert.equal(mine.body.guilds[0].role, "member");
  assert.equal((await s.call("GET", "/api/guilds/alpha-squad", undefined, s.auth(B))).body.guild.viewer.role, "member");
});

test("сурет: нақты PNG қабылданады, ескісі өшеді; жалған/өлшемі қате/үлкен файл және бөтен басшы тоқтатылады", opts, async () => {
  const ok1 = await upload(A, guildId, "logo", png(512, 512));
  assert.equal(ok1.status, 200, JSON.stringify(ok1.body));
  assert.match(ok1.body.url, new RegExp(`^${SUPA}/storage/v1/object/public/guild-media/guilds/${guildId}/logo-[a-f0-9]{32}\\.png$`));
  const ok2 = await upload(A, guildId, "logo", png(256, 256));
  assert.equal(ok2.status, 200);
  assert.deepEqual(storage(), ["guild-media/" + ok2.body.url.split("/guild-media/")[1]], "ескі логотип Storage-тан өшті");
  assert.equal((await upload(A, guildId, "logo", Buffer.from("<svg onload=alert(1)></svg>"))).body.error, "image_bad_format");
  assert.equal((await upload(A, guildId, "banner", png(512, 512))).body.error, "image_too_small");
  assert.equal((await upload(A, guildId, "banner", png(1200, 1200))).body.error, "image_bad_ratio");
  assert.equal((await upload(A, guildId, "logo", Buffer.alloc(5 * 1024 * 1024 + 10, 1))).status, 413, "логотип > 5 МБ");
  const { validateImage } = require("../lib/images");
  assert.equal(validateImage(Buffer.alloc(10 * 1024 * 1024 + 10, 1), "banner").code, "too_large", "баннер > 10 МБ");
  assert.equal(validateImage(Buffer.alloc(5 * 1024 * 1024, 1), "banner").code, "bad_format", "баннер 5 МБ: шектен өтеді, формат тексерісі сақталды");
  const before = storage().length;
  assert.equal((await upload(C, guildId, "banner", png(1920, 640))).status, 403, "бөтен басшы");
  assert.equal(storage().length, before, "құқық жоқ болса, жүктелген файл қалмайды");
  assert.equal((await upload(A, guildId, "banner", png(1920, 640))).status, 200);
  assert.equal(sql("select count(*) from public.guild_media_cleanup").out, "0", "кезек бос: ескі файлдар өшірілді");
});

test("матч дәлелі: басшы скриншот жүктейді (≤10 МБ, тек сурет); бөтен адам 403; иесі (PIN) кез келген гильдияның суретін өзгертеді", opts, async () => {
  const E = (await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("E") })).body.token; // Telegram 555, бөлек шек
  const g = (await s.call("POST", "/api/admin/guilds", { slug: "proof-team", name: "Proof Team", game: "Brawl Stars", leaderTelegramId: 555, leaderName: "Leader E" }, admin)).body.id;
  const fx = require("node:crypto").randomUUID();
  const put = async (h, buf, q = g) => { const r = await fetch(s.base + `/api/tournaments/fixtures/${fx}/proof-image?guild=${q}`, { method: "PUT", headers: { "Content-Type": "image/png", ...h }, body: buf }); return { status: r.status, body: await r.json().catch(() => null) }; };
  const ok = await put(s.auth(E), png(1280, 720));
  assert.equal(ok.status, 200, JSON.stringify(ok.body));
  assert.match(ok.body.url, new RegExp(`^${SUPA}/storage/v1/object/public/guild-media/proofs/${fx}/${g}-[a-f0-9]{32}\\.png$`));
  assert.ok(storage().includes("guild-media/" + ok.body.url.split("/guild-media/")[1]), "Storage-та сақталды");
  assert.equal((await put(s.auth(E), Buffer.from("<svg onload=alert(1)></svg>"))).body.error, "image_bad_format");
  assert.equal((await put(s.auth(E), Buffer.alloc(10 * 1024 * 1024 + 10, 1))).status, 413, "дәлел > 10 МБ");
  const { validateImage } = require("../lib/images");
  assert.equal(validateImage(png(100, 100), "proof").code, "too_small");
  const before = storage().length;
  assert.equal((await put(s.auth(C), png(1280, 720))).status, 403, "басқа гильдияның басшысы");
  assert.equal((await put({}, png(1280, 720))).status, 401, "кірмеген");
  assert.equal((await put(s.auth(E), png(1280, 720), "not-a-uuid")).status, 400);
  assert.equal(storage().length, before, "құқық жоқ болса файл қалмайды");
  assert.equal((await put(admin, png(1280, 720))).status, 200, "иесі (PIN)");
  assert.equal((await upload(null, g, "logo", png(512, 512), admin)).status, 200, "иесі бөтен гильдияның логотипін өзгертеді");
  assert.equal((await upload(null, g, "banner", png(1920, 640), admin)).status, 200, "иесі бөтен гильдияның баннерін өзгертеді");
  assert.equal((await upload(null, g, "logo", png(512, 512), { Authorization: admin.Authorization })).status, 403, "PIN-сіз иесі — тек басшы емес");
  assert.ok(storage().some(k => k.includes("/proofs/")), "тазалау дәлелдерге тиіспейді");
});

test("тазалау кезегі: Storage істен шықса файл кезекте қалады, кейін қайталанып өшеді; қолданыстағы файл өшпейді", opts, async () => {
  const flag = path.join(dir, "storage-remove-fail");
  const before = await upload(A, guildId, "logo", png(300, 300));
  assert.equal(before.status, 200);
  const oldPath = "guild-media/" + before.body.url.split("/guild-media/")[1];
  fs.writeFileSync(flag, "1");
  const next = await upload(A, guildId, "logo", png(320, 320));
  assert.equal(next.status, 200, "Storage өшіре алмаса да жаңа логотип орнатылады");
  assert.ok(storage().includes(oldPath), "ескі файл әзірге Storage-та");
  const row = sql("select attempts || ':' || state || ':' || last_error || ':' || (next_attempt_at > now())::text from public.guild_media_cleanup").out;
  assert.equal(row, "1:pending:storage 503:true", "сәтсіздік тіркелді, кідіріспен қайталанады");
  fs.unlinkSync(flag);
  sql("update public.guild_media_cleanup set next_attempt_at = now()"); // уақыт өтті
  assert.equal((await s.call("DELETE", `/api/guilds/${guildId}/media/banner`, null, s.auth(A))).status, 200); // кез келген медиа әрекеті кезекті іске қосады
  assert.ok(!storage().includes(oldPath), "қайталауда ескі файл өшті");
  assert.equal(sql("select count(*) from public.guild_media_cleanup").out, "0");
  // Қолданыстағы файл кезекке қате түссе де өшпейді
  const live = "guild-media/" + next.body.url.split("/guild-media/")[1];
  sql(`select public.a782_media_cleanup_enqueue('${live.slice("guild-media/".length)}', 'uncertain', 0)`);
  await s.call("DELETE", `/api/guilds/${guildId}/media/banner`, null, s.auth(A));
  assert.ok(storage().includes(live), "қолданыстағы логотип Storage-та қалды");
  assert.equal(sql("select count(*) from public.guild_media_cleanup").out, "0", "жазба кезектен алынды");
});

test("иесіз файл: кезек жазбасы жүктеуден бұрын жасалады; кезек қолжетімсіз болса файл жүктелмейді", opts, async () => {
  const files = storage().length;
  sql("alter function public.a782_media_cleanup_enqueue(text, text, int) rename to a782_media_cleanup_enqueue_off"); // кезек уақытша жоқ
  try {
    const r = await upload(A, guildId, "logo", png(256, 256));
    assert.equal(r.status, 503); assert.equal(r.body.error, "storage_queue_unavailable");
    assert.equal(storage().length, files, "Storage-ке ештеңе жүктелмеді");
  } finally { sql("alter function public.a782_media_cleanup_enqueue_off(text, text, int) rename to a782_media_cleanup_enqueue"); }
  // SQL: алдын ала қойылған (алынбаған, мерзімі жетпеген) жазба файл орнатылғанда алынады; жұмысшы алған жазбадағы файл орнатылмайды
  const p1 = `guilds/${guildId}/logo-${"b".repeat(32)}.png`, p2 = `guilds/${guildId}/logo-${"c".repeat(32)}.png`;
  sql(`select public.a782_media_cleanup_enqueue('${p1}', 'uncertain', 900), public.a782_media_cleanup_enqueue('${p2}', 'uncertain', 900)`);
  assert.equal(sql(`select public.a782_set_guild_media(null, 'owner', '${guildId}', 'logo', public.a782_media_prefix() || '${p1}')`).error, undefined);
  assert.equal(sql(`select count(*) from public.guild_media_cleanup where object_path = '${p1}'`).out, "0", "сақтық жазбасы алынды, файл өшпейді");
  sql(`update public.guild_media_cleanup set attempts = 1 where object_path = '${p2}'`); // жұмысшы алды (өшіріп жатыр)
  assert.equal(sql(`select public.a782_set_guild_media(null, 'owner', '${guildId}', 'logo', public.a782_media_prefix() || '${p2}')`).error.code, "23514", "өшіріліп жатқан файл орнатылмайды");
});

test("басшылықты беру: B басшы болады, A енді басқара алмайды; иесі тоқтатса басшы өзгерте алмайды", opts, async () => {
  const view = await s.call("GET", `/api/guilds/${guildId}/manage`, undefined, s.auth(A));
  const bId = view.body.members.find(m => m.role === "member").account_id;
  assert.equal((await s.call("POST", `/api/guilds/${guildId}/transfer`, { accountId: bId, reason: "ok" }, s.auth(A))).status, 400, "себеп қысқа");
  assert.equal((await s.call("POST", `/api/guilds/${guildId}/transfer`, { accountId: bId, reason: "Тест ауыстыру" }, s.auth(A))).status, 200);
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, { name: "Hack name" }, s.auth(A))).status, 403);
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, { name: "Alpha Squad" }, s.auth(B))).status, 200);
  assert.equal((await s.call("POST", `/api/admin/guilds/${guildId}/status`, { status: "suspended", reason: "Тест" }, admin)).status, 200);
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, { name: "Alpha X" }, s.auth(B))).status, 409);
  assert.equal((await s.call("PUT", `/api/guilds/${guildId}/profile`, { name: "Alpha Owner" }, admin)).status, 200, "иесі тоқтатылғанда да өзгерте алады");
  const audit = await s.call("GET", `/api/admin/guild-audit?guild=${guildId}`, undefined, admin);
  assert.ok(audit.body.events.some(e => e.action === "guild.leadership_transferred"));
  assert.equal((await s.call("GET", `/api/admin/guild-audit?guild=${guildId}`, undefined, s.auth(B))).status, 403);
});

test("шек: бір сағатта 10-нан көп өтінім жіберуге болмайды", opts, async () => {
  let last;
  for (let i = 0; i < 11; i++) last = await s.call("POST", `/api/guilds/${guildId}/apply`, {}, s.auth(C));
  assert.equal(last.status, 429);
});

test("регрессия: бұрынғы /api/admin/games маршрутын гильдия API ұстамайды; «mine» slug-ы тыйылған; бұзылған URL сервер құлатпайды", opts, async () => {
  const old = await s.call("GET", "/api/admin/games", undefined, admin);
  assert.notEqual(old.body?.games?.[0]?.slug, "free-fire", "гильдия тізілімі ескі маршрутқа шықпайды");
  assert.equal((await s.call("POST", "/api/admin/guilds", { slug: "mine", name: "Mine", game: "Free Fire", leaderTelegramId: 444 }, admin)).status, 400);
  const raw = await new Promise(resolve => {
    const sock = require("net").connect(new URL(s.base).port, "127.0.0.1", () => sock.write("GET http://[bad HTTP/1.1\r\nHost: x\r\n\r\n"));
    let d = ""; sock.on("data", c => { d += c; sock.end(); }); sock.on("close", () => resolve(d)); sock.on("error", () => resolve(d));
  });
  assert.match(raw, /^HTTP\/1\.1 400/);
  assert.equal((await s.call("GET", "/api/guilds")).status, 200, "сервер жұмыс істеп тұр");
});

test("Storage хосты: SUPABASE_URL нақты *.supabase.co жобасы болмаса, сурет жүктелмейді", opts, async () => {
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: "https://storage.evil.example.com", PG_TEST_DB: DB });
  const files = storage().length;
  const r = await upload(A, guildId, "logo", png(256, 256));
  assert.equal(r.status, 503); assert.equal(r.body.error, "storage_not_configured");
  assert.equal(storage().length, files, "файл жүктелмеді");
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB });
  // SQL деңгейі: сервер басқа жобаның хостын жіберсе де, бекітілген мекенжайдан басқасы қабылданбайды
  const other = `https://zzzzzzzzzzzzzzzzzzzz.supabase.co/storage/v1/object/public/guild-media/guilds/${guildId}/logo-${"a".repeat(32)}.png`;
  assert.equal(sql(`select public.a782_set_guild_media(null, 'owner', '${guildId}', 'logo', '${other}')`).error.code, "23514");
});

test("оқу шегі: кірген пайдаланушы өз аккаунты бойынша санайды, бір IP-дің жалпы шегі бөлек (бір Wi-Fi/CGNAT)", opts, async () => {
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456", SUPABASE_URL: SUPA, PG_TEST_DB: DB, GUILD_READ_PER_IP: "300" });
  const get = h => s.call("GET", "/api/games", undefined, h);
  for (let i = 0; i < 120; i++) assert.equal((await get(s.auth(A))).status, 200);
  assert.equal((await get(s.auth(A))).status, 429, "A өз шегіне (120/мин) жетті");
  assert.equal((await get(s.auth(C))).status, 200, "сол IP-дегі C-ге A-ның шегі әсер етпейді");
  for (let i = 0; i < 119; i++) assert.equal((await get(s.auth(C))).status, 200);
  assert.equal((await get(s.auth(C))).status, 429);
  for (let i = 0; i < 60; i++) assert.equal((await get()).status, 200, "кірмеген қонақ IP бойынша");
  assert.equal((await get()).status, 429, "IP-дің жалпы шегі (тестте 300)");
  assert.equal((await get(s.auth(B))).status, 429, "IP жалпы шегіне жеткенде кірген пайдаланушыға да 429");
});

