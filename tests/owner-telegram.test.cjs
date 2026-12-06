// Owner тек ADMIN_TELEGRAM_ID (бот растаған сандық ID) бойынша; PIN міндетті; email/username құқық бермейді.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { workspace, start, tgKey } = require("./support/server.cjs");

// preload: A→111 (@user1), B→222, C→333 (@user3)
const tg = async (s, ch, extra) => (await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey(ch), ...extra }, extra && extra.headers));

test("ADMIN_TELEGRAM_ID: Owner Telegram арқылы кіреді, PIN-мен admin ашылады; басқалар — жоқ", async () => {
  const dir = workspace();
  let s = await start(dir);
  const mail = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  await s.call("POST", "/api/register", mail);
  await s.stop();
  s = await start(dir, { ADMIN_TELEGRAM_ID: "333", ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "654321" });
  try {
    const o = s.auth((await tg(s, "C")).body.token);
    assert.equal((await s.call("GET", "/api/me", undefined, o)).body.user.isOwner, true, "333 — Owner");
    assert.equal((await s.call("GET", "/api/admin/users", undefined, o)).status, 403, "PIN-сіз admin жоқ");
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "000000" }, o)).status, 403, "қате PIN");
    const adm = (await s.call("POST", "/api/admin/login", { pin: "654321" }, o)).body.token;
    assert.ok(adm);
    assert.equal((await s.call("GET", "/api/admin/users", undefined, { ...o, "x-admin-token": adm })).status, 200);

    const a = s.auth((await tg(s, "A")).body.token);
    assert.equal((await s.call("GET", "/api/me", undefined, a)).body.user.isOwner, false, "басқа Telegram ID — Owner емес");
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "654321" }, a)).status, 403);
    assert.equal((await s.call("GET", "/api/admin/users", undefined, { ...a, "x-admin-token": adm })).status, 403, "Owner токені басқа сессияда жарамсыз");

    const m = s.auth((await s.call("POST", "/api/login", mail)).body.token);
    assert.equal((await s.call("GET", "/api/me", undefined, m)).body.user.isOwner, false, "ADMIN_TELEGRAM_ID бар кезде ADMIN_EMAIL құқық бермейді");
    assert.equal((await s.call("POST", "/api/admin/login", { pin: "654321" }, m)).status, 403);
  } finally { await s.stop(); }
});

test("Owner аккаунты Telegram байлауы арқылы сақталады (деректері сол аккаунтта)", async () => {
  const dir = workspace();
  const s = await start(dir, { ADMIN_TELEGRAM_ID: "222", ADMIN_PIN: "654321" });
  try {
    const reg = await s.call("POST", "/api/register", { email: "me@example.com", password: "pass-123456", nick: "Me" });
    const u = s.auth(reg.body.token);
    assert.equal((await s.call("GET", "/api/me", undefined, u)).body.user.isOwner, false, "байламай тұрып — Owner емес");
    assert.equal((await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("B"), link: true }, u)).status, 200);
    const me = (await s.call("GET", "/api/me", undefined, u)).body.user;
    assert.equal(me.isOwner, true, "сол аккаунт Owner болды");
  } finally { await s.stop(); }
});

test("ADMIN_TELEGRAM_ID қате болса — ешкім Owner емес (ADMIN_EMAIL-ге қайтпайды)", async () => {
  const dir = workspace();
  let s = await start(dir);
  const mail = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  await s.call("POST", "/api/register", mail);
  await s.stop();
  s = await start(dir, { ADMIN_TELEGRAM_ID: "@user3", ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "654321" });
  try {
    const c = s.auth((await tg(s, "C")).body.token);
    assert.equal((await s.call("GET", "/api/me", undefined, c)).body.user.isOwner, false, "username — құқық емес");
    const m = s.auth((await s.call("POST", "/api/login", mail)).body.token);
    assert.equal((await s.call("GET", "/api/me", undefined, m)).body.user.isOwner, false);
  } finally { await s.stop(); }
});

test("Басшыны @username бойынша іздеу: тек Owner+PIN; нақты ID, аты, сайтқа тіркелгені", async () => {
  const s = await start(workspace(), { ADMIN_TELEGRAM_ID: "333", ADMIN_PIN: "654321" });
  try {
    const o = s.auth((await tg(s, "C")).body.token);
    const a = s.auth((await tg(s, "A")).body.token);
    assert.equal((await s.call("GET", "/api/admin/telegram-users?q=user", undefined, o)).status, 403, "PIN-сіз жоқ");
    assert.equal((await s.call("GET", "/api/admin/telegram-users?q=user", undefined, a)).status, 403, "Owner емес");
    const adm = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "654321" }, o)).body.token };
    const all = (await s.call("GET", "/api/admin/telegram-users?q=user", undefined, adm)).body.users;
    assert.equal(all.length, 5);
    const one = (await s.call("GET", "/api/admin/telegram-users?q=%40User2", undefined, adm)).body.users;
    assert.deepEqual(one, [{ telegramId: "222", username: "@user2", name: "Player2", siteRegistered: false }]);
    const reg = Object.fromEntries(all.map(u => [u.telegramId, u.siteRegistered]));
    assert.equal(reg["111"], true); assert.equal(reg["333"], true); assert.equal(reg["444"], false, "сайтқа кірмеген");
    assert.equal((await s.call("GET", "/api/admin/telegram-users?q=us_r", undefined, adm)).body.users.length, 0, "_ — қойылмалы таңба емес");
    for (const q of ["ab", "a%25b", "x".repeat(33), ""]) assert.equal((await s.call("GET", "/api/admin/telegram-users?q=" + q, undefined, adm)).status, 400, q);
  } finally { await s.stop(); }
});
