// Бұрыннан істеп тұрған функциялар бұзылмағанын тексеру
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { workspace, start, readData, tgKey } = require("./support/server.cjs");

const user = (n = 1) => ({ email: `user${n}@example.com`, password: "test-pass-" + n, nick: "Player" + n });

test("басты бет пен ашық деректер, ішкі файлдар жабық", async () => {
  const s = await start(workspace());
  try {
    const page = await fetch(s.base + "/", { headers: { "Accept-Encoding": "gzip" } });
    assert.equal(page.status, 200);
    assert.equal(page.headers.get("content-encoding"), "gzip");
    assert.match(await page.text(), /<div id="splash"/);
    for (const [name, value] of [["x-frame-options", "DENY"], ["x-content-type-options", "nosniff"],
      ["referrer-policy", "strict-origin-when-cross-origin"]]) assert.equal(page.headers.get(name), value);
    const data = await s.call("GET", "/api/data");
    assert.equal(data.status, 200);
    assert.equal(data.body.demoPay, false);
    assert.equal(data.body.games.length, 7);
    assert.ok(!("users" in data.body) && !("sessions" in data.body) && !("orders" in data.body));
    for (const file of ["/server.js", "/data.json", "/.env", "/lib/backup.js", "/package.json", "/scripts/backup-tool.cjs"]) {
      assert.equal((await s.call("GET", file)).status, 404, file);
    }
  } finally { await s.stop(); }
});

test("тіркелу, кіру, профиль, шығу", async () => {
  const s = await start(workspace());
  try {
    const reg = await s.call("POST", "/api/register", user());
    assert.equal(reg.status, 200);
    assert.equal((await s.call("POST", "/api/register", user())).status, 409);
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(reg.body.token))).body.user.nick, "Player1");
    const upd = await s.call("PUT", "/api/me", { nick: "Жаңа", bio: "сәлем" }, s.auth(reg.body.token));
    assert.equal(upd.body.user.nick, "Жаңа");
    assert.equal((await s.call("POST", "/api/login", { ...user(), password: "wrong-pass" })).status, 401);
    assert.equal((await s.call("POST", "/api/login", { email: "nobody@example.com", password: "x" })).status, 401);
    const login = await s.call("POST", "/api/login", user());
    assert.equal(login.status, 200);
    assert.equal((await s.call("POST", "/api/logout", undefined, s.auth(login.body.token))).status, 200);
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(login.body.token))).status, 401);
    assert.equal((await s.call("GET", "/api/me", undefined, s.auth(reg.body.token))).status, 200, "басқа сессия қалады");
  } finally { await s.stop(); }
});

test("Telegram арқылы кіру: кілт бір рет, аккаунтқа байлау, статистика", async () => {
  const s = await start(workspace());
  try {
    const first = await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("A") });
    assert.equal(first.status, 200);
    assert.equal((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("A") })).status, 401);
    assert.equal((await s.call("POST", "/api/telegram/login", { identifier: "x", key: "IBX-123" })).status, 400);
    const reg = await s.call("POST", "/api/register", user(2));
    const link = await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("B"), link: true }, s.auth(reg.body.token));
    assert.equal(link.status, 200);
    assert.equal(link.body.user.id, reg.body.user.id);
    const again = await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("C"), link: true }, s.auth(reg.body.token));
    assert.equal(again.status, 409, "бір аккаунтқа екі Telegram байланбайды");
    assert.equal((await s.call("GET", "/api/telegram/stats")).status, 401);
    assert.equal((await s.call("GET", "/api/telegram/stats", undefined, s.auth(link.body.token))).status, 200);
  } finally { await s.stop(); }
});

test("тапсырыс, demo төлем, VIP, күнделікті билет, ұтыс", async () => {
  const dir = workspace();
  let s = await start(dir);
  try {
    const { body: { token } } = await s.call("POST", "/api/register", user());
    const a = s.auth(token);
    const data = readData(dir);
    data.products = [{ id: "p1", name: { kk: "Тауар" }, price: 1000 }];
    require("fs").writeFileSync(dir + "/data.json", JSON.stringify(data));
    await s.stop();
    s = await start(dir);
    assert.equal((await s.call("POST", "/api/orders", { items: [{ id: "p1" }], method: "demo" }, a)).status, 400, "demo әдепкіде өшірулі");
    const tg = await s.call("POST", "/api/orders", { items: [{ id: "p1" }], method: "telegram" }, a);
    assert.equal(tg.status, 201);
    assert.equal(tg.body.status, "pending");
    assert.equal((await s.call("POST", "/api/vip/trial", {}, a)).status, 200);
    assert.equal((await s.call("POST", "/api/vip/trial", {}, a)).status, 409);
    assert.equal((await s.call("POST", "/api/me/daily", {}, a)).status, 200);
    assert.equal((await s.call("POST", "/api/me/daily", {}, a)).status, 429);
    const gw = readData(dir).giveaways.find(g => !g.winner);
    if (gw) {
      const enter = await s.call("POST", `/api/giveaways/${gw.id}/enter`, {}, a);
      assert.ok([200, 400].includes(enter.status), "билет жетпесе 400");
    }
    await s.stop();
    s = await start(dir, { DEMO_PAY: "1" });
    const demo = await s.call("POST", "/api/orders", { items: [{ id: "p1" }], method: "demo" }, a);
    assert.equal(demo.body.status, "paid", "DEMO_PAY=1 болса ғана істейді");
  } finally { await s.stop(); }
});

test("админ: тек иесі және тек PIN-мен", async () => {
  const dir = workspace();
  let s = await start(dir);
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  await s.call("POST", "/api/register", owner);
  const other = await s.call("POST", "/api/register", user(3));
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456" });
  try {
    const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    const x = s.auth(other.body.token);
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "123456" }, x)).status, 403, "басқа адам кіре алмайды");
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "000000" }, o)).status, 403);
    const pin = await s.call("POST", "/api/admin/login", { pin: "123456" }, o);
    assert.equal(pin.status, 200);
    const adm = { ...o, "x-admin-token": pin.body.token };
    assert.equal((await s.call("GET", "/api/admin/users", undefined, adm)).status, 200);
    assert.equal((await s.call("GET", "/api/admin/users", undefined, o)).status, 403, "PIN токенінсіз");
    assert.equal((await s.call("GET", "/api/admin/users", undefined, { ...x, "x-admin-token": pin.body.token })).status, 403,
      "админ токені басқа аккаунтпен істемейді");
    assert.equal((await s.call("POST", "/api/register", { ...owner, email: "OWNER@gmail.com" })).status, 409);
  } finally { await s.stop(); }
});
