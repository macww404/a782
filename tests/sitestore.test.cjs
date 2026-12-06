// Сайт деректері Supabase-те (5-кезең): нақты SQL функциялары жергілікті PostgreSQL-де орындалады.
// PostgreSQL жоқ болса, тесттер «skipped» болып белгіленеді (өтті деп есептелмейді).
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_site_store_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const KEY = "local-test-secret-do-not-log";
const user = (n = 1) => ({ email: `site${n}@example.com`, password: "test-pass-" + n, nick: "Site" + n });
const one = q => { const r = sql(q); if (r.error) throw new Error(r.error.code + " " + r.error.message); return r.out; };
const supa = dir => start(dir, { SITE_STORE: "", SUPABASE_URL: "https://abcdefghijklmnopqrst.supabase.co", SUPABASE_SECRET_KEY: KEY, PG_TEST_DB: DB });
const flag = (dir, f, on) => on ? fs.writeFileSync(path.join(dir, f), "") : fs.rmSync(path.join(dir, f), { force: true });

let dir, s, token1, oldToken;

test.before(async () => {
  if (!ready) return;
  dir = workspace();
  // Бастапқы JSONBin құжаты: файл режимінде бір пайдаланушы тіркеліп, data.json импортталады
  let f = await start(dir);
  const reg = await f.call("POST", "/api/register", user(1));
  assert.equal(reg.status, 200);
  oldToken = reg.body.token;
  await f.stop();
  const doc = fs.readFileSync(path.join(dir, "data.json"), "utf8");
  fs.rmSync(path.join(dir, "data.json"));
  // Импорттан бұрын сервер іске қосылмайды (бос деректермен жазып жібермейді)
  // (start() «порт» сөзін күтеді — «импортталмаған» сөзінде де бар, сондықтан тыңдау жолын бөлек тексереміз)
  const pre = await supa(dir).catch(error => ({ error }));
  if (pre.error) assert.match(String(pre.error), /импортталмаған/);
  else {
    await new Promise(r => setTimeout(r, 300));
    assert.match(pre.log(), /импортталмаған/);
    assert.doesNotMatch(pre.log(), /DIGITAL: порт \d/, "сервер тыңдауды бастамады");
    await pre.stop();
  }
  const sha = crypto.createHash("sha256").update(doc).digest("hex");
  one(`set role service_role; select public.a782_site_import(${"'" + doc.replace(/'/g, "''") + "'"}::jsonb, '${sha}')`);
  s = await supa(dir);
});
test.after(async () => { if (s) await s.stop(); if (ready) pg.dropDb(DB); });

test("Supabase: импортталған аккаунтпен кіру, ескі сессия жоқ, data.json жазылмайды", opts, async () => {
  assert.equal(one("select count(*) from public.site_sessions"), "0", "ескі сессиялар көшірілмеді");
  const r = await s.call("POST", "/api/login", user(1));
  assert.equal(r.status, 200, "құпия сөз хэші сақталған");
  token1 = r.body.token;
  assert.equal(one("select count(*) from public.site_sessions"), "1", "жаңа сессия дерекқорда (тек хэш)");
  assert.equal(one(`select count(*) from public.site_sessions where key = 'h:' || encode(sha256(convert_to('${token1}', 'UTF8')), 'hex')`), "1");
  assert.ok(!fs.existsSync(path.join(dir, "data.json")), "жергілікті файл жазылмайды");
});

test("Supabase: бір пайдаланушының әрекеті тек өз жолын жазады", opts, async () => {
  const rev1 = one("select revision from public.site_users where email = 'site1@example.com'");
  const settingsRev = one("select coalesce(sum(revision), 0) from public.site_settings");
  const r = await s.call("POST", "/api/register", user(2));
  assert.equal(r.status, 200);
  assert.equal(one("select count(*) from public.site_users"), "2");
  assert.equal(one("select revision from public.site_users where email = 'site1@example.com'"), rev1, "басқа пайдаланушы қайта жазылмады");
  assert.equal(one("select coalesce(sum(revision), 0) from public.site_settings"), settingsRev, "баптаулар қайта жазылмады");
  assert.equal(one("select count(*) from public.accounts a join public.site_users u on u.account_id = a.id where u.email = 'site2@example.com' and a.legacy_site_id = u.legacy_id"), "1", "accounts-та аккаунт бар");
  const p = await s.call("PUT", "/api/me", { nick: "Renamed2" }, s.auth(r.body.token));
  assert.equal(p.status, 200);
  assert.equal(one("select doc ->> 'nick' from public.site_users where email = 'site2@example.com'"), "Renamed2");
  assert.equal(one("select display_name from public.accounts a join public.site_users u on u.account_id = a.id where u.email = 'site2@example.com'"), "Renamed2");
});

test("Supabase: рулетка — түбіртек бір рет, қайталау жазбайды", opts, async () => {
  const before = Number(one("select (doc ->> 'tickets')::int from public.site_users where email = 'site1@example.com'"));
  const requestId = "rq-" + crypto.randomBytes(10).toString("hex");
  const r = await s.call("POST", "/api/wheel/spin", { requestId }, s.auth(token1));
  assert.equal(r.status, 200, JSON.stringify(r.body));
  assert.equal(one("select count(*) from public.site_spin_receipts"), "1");
  const rev = one("select revision from public.site_users where email = 'site1@example.com'");
  const again = await s.call("POST", "/api/wheel/spin", { requestId }, s.auth(token1));
  assert.equal(again.status, 200);
  assert.equal(again.body.replayed, true);
  assert.equal(one("select revision from public.site_users where email = 'site1@example.com'"), rev, "қайталау жазу жасамады");
  assert.equal(Number(one("select (doc ->> 'tickets')::int from public.site_users where email = 'site1@example.com'")), before - 1 + (r.body.prize.kind === "tickets" ? r.body.prize.val : 0), "билет бір рет алынды");
});

test("Supabase істен шықса: тек жазу 503, оқу істейді, кейін тұрақты бұғат жоқ", opts, async () => {
  flag(dir, "pg-fail", true);
  try {
    const r = await s.call("POST", "/api/register", user(3));
    assert.equal(r.status, 503);
    assert.equal(r.body.error, "storage_failed");
    assert.equal((await s.call("GET", "/api/data")).status, 200, "оқу істейді");
    assert.equal((await s.call("GET", "/")).status, 200, "басты бет істейді");
  } finally { flag(dir, "pg-fail", false); }
  const ok = await s.call("POST", "/api/register", user(3));
  assert.equal(ok.status, 200, "Supabase қалпына келгенде жазу қайта істейді (restart керек емес)");
  assert.equal(one("select count(*) from public.site_users where email = 'site3@example.com'"), "1");
  assert.ok(!s.log().includes(KEY), "кілт логқа жазылмайды");
});

test("Жауап жоғалса: жазу бір рет қана қолданылады, келесі сұраныс нақты күйді көреді", opts, async () => {
  flag(dir, "pg-lose-response", true);
  let r;
  try { r = await s.call("POST", "/api/register", user(4)); } finally { flag(dir, "pg-lose-response", false); }
  assert.equal(r.status, 503, "нәтиже белгісіз — клиентке сәтті деп айтылмайды");
  assert.equal(one("select count(*) from public.site_users where email = 'site4@example.com'"), "1", "қайталаулар (сол commit_id) екінші рет жазбады");
  const again = await s.call("POST", "/api/register", user(4));
  assert.equal(again.status, 409, "сервер дерекқордан қайта оқыды: пайдаланушы бар");
  assert.equal((await s.call("POST", "/api/login", user(4))).status, 200, "сол аккаунтпен кіруге болады");
});

test("Қақтығыс: дерекқордағы жол басқа жазумен өзгерсе — 409, үстінен баспайды, қайталау істейді", opts, async () => {
  one(`update public.site_users set doc = jsonb_set(doc, '{bio}', '"сырттан"'), revision = revision + 1 where email = 'site1@example.com'`);
  const r = await s.call("PUT", "/api/me", { bio: "менікі" }, s.auth(token1));
  assert.equal(r.status, 409);
  assert.equal(one("select doc ->> 'bio' from public.site_users where email = 'site1@example.com'"), "сырттан", "басқа жазу сақталды");
  const again = await s.call("PUT", "/api/me", { bio: "менікі" }, s.auth(token1));
  assert.equal(again.status, 200, "қайта жүктелгеннен кейін қайталау сәтті");
  assert.equal(one("select doc ->> 'bio' from public.site_users where email = 'site1@example.com'"), "менікі");
});

test("Кері экспорт: дерекқордағы құжат сервер жадымен сәйкес, 100 KB шегін тексеруге болады", opts, async () => {
  const doc = JSON.parse(one("set role service_role; select public.a782_site_export(false)::text"));
  assert.equal(doc.users.length, 4);
  assert.ok(doc.owner && doc.prizes && doc.vipPlans, "баптаулар бар");
  assert.deepEqual(doc.sessions, {}, "сессиялар экспортқа кірмейді");
  assert.ok(Buffer.byteLength(JSON.stringify(doc)) < 100000);
});

test("Қайта кіру: JSONBin кезіндегі токен жарамсыз (сессиялар көшірілмеді)", opts, async () => {
  assert.ok(oldToken);
  assert.equal((await s.call("GET", "/api/me", undefined, s.auth(oldToken))).status, 401);
});

test("Telegram арқылы кіру: жаңа сайт аккаунты + accounts байланысы; бот аккаунты бар болса, сол қолданылады", opts, async () => {
  const tgKey = ch => "IBX-" + ch.repeat(32);
  // Бот/гильдия арқылы бұрын құрылған аккаунт (сайт профилі жоқ): Telegram 333
  one("insert into public.accounts (telegram_id, display_name) values (333, 'FromBot')");
  const before = Number(one("select count(*) from public.accounts"));
  const r = await s.call("POST", "/api/telegram/login", { identifier: "@user3", key: tgKey("C") });
  assert.equal(r.status, 200, JSON.stringify(r.body));
  assert.equal(Number(one("select count(*) from public.accounts")), before, "жаңа accounts жолы құрылмады — бот аккаунты қолданылды");
  assert.equal(one("select count(*) from public.site_users s join public.accounts a on a.id = s.account_id where a.telegram_id = 333 and a.legacy_site_id = s.legacy_id"), "1");
  // Жаңа Telegram пайдаланушысы: 111
  const n = await s.call("POST", "/api/telegram/login", { identifier: "@user1", key: tgKey("A") });
  assert.equal(n.status, 200);
  assert.equal(one("select count(*) from public.site_users s join public.accounts a on a.id = s.account_id where a.telegram_id = 111"), "1");
  assert.equal((await s.call("GET", "/api/me", undefined, s.auth(n.body.token))).status, 200);
});

test("Telegram байлау: email аккаунтына Telegram байланды, accounts-та да; бөтен Telegram 409", opts, async () => {
  const tgKey = ch => "IBX-" + ch.repeat(32);
  const login = await s.call("POST", "/api/login", user(2));
  assert.equal(login.status, 200);
  const r = await s.call("POST", "/api/telegram/login", { identifier: "@user2", key: tgKey("B"), link: true }, s.auth(login.body.token));
  assert.equal(r.status, 200, JSON.stringify(r.body));
  assert.equal(one("select a.telegram_id from public.accounts a join public.site_users s on s.account_id = a.id where s.email = 'site2@example.com'"), "222");
  const busy = await s.call("POST", "/api/telegram/login", { identifier: "@user4", key: tgKey("D"), link: true }, s.auth(login.body.token));
  assert.equal(busy.status, 409, "бір аккаунтқа екінші Telegram байланбайды");
});
