// Қауіпсіздік: сессиялар, сұраныс шегі, JSONBin-ге жазу
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const { workspace, start, readData, writeData, tgKey } = require("./support/server.cjs");

const user = (n = 1) => ({ email: `user${n}@example.com`, password: "test-pass-" + n, nick: "Player" + n });

test("сессия базада тек хэш болып сақталады", async () => {
  const dir = workspace();
  const s = await start(dir);
  try {
    const { body: { token } } = await s.call("POST", "/api/register", user());
    const raw = fs.readFileSync(path.join(dir, "data.json"), "utf8");
    assert.ok(!raw.includes(token), "токеннің өзі базада жоқ");
    const sessions = Object.entries(readData(dir).sessions);
    assert.equal(sessions.length, 1);
    assert.match(sessions[0][0], /^h:[a-f0-9]{64}$/);
    assert.ok(sessions[0][1].exp > Date.now() + 89 * 864e5);
  } finally { await s.stop(); }
});

test("ескі сессиялар өшпейді, хэшке ауысады; мерзімі өткені істемейді", async () => {
  const dir = workspace();
  let s = await start(dir);
  const { body: { token, user: u } } = await s.call("POST", "/api/register", user());
  await s.stop();
  const legacy = "ab".repeat(32);
  const data = readData(dir);
  data.sessions = { [legacy]: u.id };
  writeData(dir, data);
  s = await start(dir);
  try {
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(legacy))).status, 200, "ескі сессия істейді");
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(token))).status, 401, "базада жоқ сессия");
    await s.call("PUT", "/api/me", { nick: "x" }, s.auth(legacy));
    const saved = fs.readFileSync(path.join(dir, "data.json"), "utf8");
    assert.ok(!saved.includes(legacy), "сақталғанда ашық токен қалмайды");
    await s.stop();
    const expired = readData(dir);
    for (const v of Object.values(expired.sessions)) v.exp = Date.now() - 1;
    writeData(dir, expired);
    s = await start(dir);
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(legacy))).status, 401, "мерзімі өткен");
  } finally { await s.stop(); }
});

test("бір адамда ең көбі 20 сессия; бұрыс токен серверді құлатпайды", async () => {
  const dir = workspace();
  const s = await start(dir);
  try {
    const first = await s.call("POST", "/api/register", user());
    for (let i = 0; i < 21; i++) await s.call("POST", "/api/login", user());
    assert.equal(Object.keys(readData(dir).sessions).length, 20);
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(first.body.token))).status, 401, "ең ескісі өшті");
    for (const bad of ["", "x", "z".repeat(64), "a".repeat(5000), "__proto__", "constructor"]) {
      assert.equal((await s.call("GET", "/api/me", undefined, { Authorization: "Bearer " + bad })).status, 401);
    }
    assert.equal((await s.call("GET", "/api/data")).status, 200);
  } finally { await s.stop(); }
});

test("құпиясөзді таңдап көруге шек: 10 қате кірістен кейін 15 минут бұғат", async () => {
  const s = await start(workspace());
  try {
    await s.call("POST", "/api/register", user());
    for (let i = 0; i < 10; i++) {
      assert.equal((await s.call("POST", "/api/login", { ...user(), password: "wrong-" + i })).status, 401);
    }
    assert.equal((await s.call("POST", "/api/login", user())).status, 429, "дұрыс құпиясөз де уақытша бұғатталады");
    await s.call("POST", "/api/register", user(2));
    assert.equal((await s.call("POST", "/api/login", user(2))).status, 200, "басқа аккаунт бұғатталмайды");
    for (let i = 0; i < 25; i++) await s.call("POST", "/api/login", { email: `x${i}@example.com`, password: "nope" });
    assert.equal((await s.call("POST", "/api/login", user(2))).status, 429, "бір IP-ден 30 қатеден кейін");
  } finally { await s.stop(); }
});

test("жаппай тіркелуге, Telegram кілтін және PIN-ді таңдап көруге шек", async () => {
  const dir = workspace();
  let s = await start(dir);
  try {
    for (let i = 0; i < 10; i++) assert.equal((await s.call("POST", "/api/register", user(10 + i))).status, 200);
    assert.equal((await s.call("POST", "/api/register", user(99))).status, 429);
    const other = { "X-Forwarded-For": "10.0.0.9" };
    assert.equal((await s.call("POST", "/api/register", user(98), other)).status, 200, "басқа IP");
    for (let i = 0; i < 20; i++) {
      await s.call("POST", "/api/telegram/login", { identifier: "x", key: "IBX-" + String(i).padStart(32, "0") });
    }
    assert.equal((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("D") })).status, 429);
    await s.stop();
    s = await start(dir, { ADMIN_EMAIL: "user10@example.com".replace("example.com", "gmail.com"), ADMIN_PIN: "654321" });
  } finally { await s.stop(); }
});

test("PIN-ді 10 рет қате енгізсе, бұғатталады", async () => {
  const dir = workspace();
  let s = await start(dir);
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  await s.call("POST", "/api/register", owner);
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "654321" });
  try {
    const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    for (let i = 0; i < 10; i++) assert.equal((await s.call("POST", "/api/admin/login", { pin: "00000" + i }, o)).status, 403);
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "654321" }, o)).status, 429);
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "654321" }, { ...o, "X-Forwarded-For": "10.9.9.9" })).status, 429, "IP ауыстыру бұғатты айналып өтпейді");
  } finally { await s.stop(); }
});

test("PIN: латын емес және қате пішімді кіріс 500 бермейді, әрқайсысы шекке саналады, дұрыс PIN саналмайды", async () => {
  const dir = workspace();
  let s = await start(dir);
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  await s.call("POST", "/api/register", owner);
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "654321" });
  try {
    const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    const pin = v => s.call("POST", "/api/admin/login", { pin: v }, o);
    for (let i = 0; i < 12; i++) assert.equal((await pin("654321")).status, 200, "дұрыс PIN шекті толтырмайды");
    // Ұзындығы PIN-мен бірдей кириллица, эмодзи, толық енді цифрлар; сан, массив, объект, бос, null, тым ұзын
    const bad = ["парөлі", "🔒🔒🔒", "６５４３２１", "654321\u0000", 654321, ["654321"], { a: 1 }, "", null, "6".repeat(5000)];
    assert.equal(bad.length, 10);
    for (const v of bad) {
      const r = await pin(v);
      assert.equal(r.status, 403, JSON.stringify(v).slice(0, 30));
      assert.equal(r.body.error, "bad_pin");
    }
    assert.equal((await pin("654321")).status, 429, "қате пішімді әрекеттер де бұғаттайды");
    assert.ok(!/TIMING_SAFE|RangeError|654321/.test(s.log()), "логта қате де, PIN де жоқ");
  } finally { await s.stop(); }
  // Латын емес PIN орнатылса да кіру жұмыс істейді
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "Құпия-2031" });
  try {
    const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "Құпия-2032" }, o)).status, 403);
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "Құпия-2031" }, o)).status, 200);
  } finally { await s.stop(); }
});

test("Owner admin токені PIN енгізген сессияға байланған; сессиясыз logout базаға жазбайды", async () => {
  const dir = workspace();
  let s = await start(dir);
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  await s.call("POST", "/api/register", owner);
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "654321" });
  try {
    const o1 = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    const o2 = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    const adm = (await s.call("POST", "/api/admin/login", { pin: "654321" }, o1)).body.token;
    assert.equal((await s.call("GET", "/api/admin/orders", undefined, { ...o1, "x-admin-token": adm })).status, 200);
    assert.equal((await s.call("GET", "/api/admin/orders", undefined, { ...o2, "x-admin-token": adm })).status, 403, "көшірілген admin токен басқа сессияда істемейді");
    const before = fs.statSync(path.join(dir, "data.json")).mtimeMs;
    for (let i = 0; i < 5; i++) assert.equal((await s.call("POST", "/api/logout", {})).status, 200);
    assert.equal(fs.statSync(path.join(dir, "data.json")).mtimeMs, before, "сессиясыз logout базаны қайта жазбайды");
    assert.equal((await s.call("POST", "/api/logout", {}, o1)).status, 200);
    assert.equal((await s.call("GET", "/api/admin/orders", undefined, { ...o1, "x-admin-token": adm })).status, 403, "logout-тан кейін admin токен жарамсыз");
  } finally { await s.stop(); }
});

// JSONBin сақтауы алынып тасталды (5-кезең): Supabase сақтау қабатының тесттері — tests/sitestore.test.cjs

test("PIN өрістері (Профиль, Гильдия): password, әріп пен таңбаға шектеу және сандық пернетақта жоқ", () => {
  const html = fs.readFileSync(path.join(__dirname, "..", "public", "index.html"), "utf8");
  const fields = html.match(/<input name="pin"[^>]*>/g) || [];
  assert.equal(fields.length, 2);
  for (const f of fields) {
    assert.ok(f.includes('type="password"') && f.includes("required"), f);
    assert.ok(!/inputmode|pattern=|maxlength/.test(f), "шектеу: " + f);
  }
});
