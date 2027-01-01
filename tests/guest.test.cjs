// Қонақ аккаунт: поштасыз кіру, сыйлық/сатып алу шектеуі, Telegram байланыстыру, жиілік шегі
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { workspace, start, tgKey } = require("./support/server.cjs");

test("қонақ: кіреді, сыйлық пен сатып алу жабық, Telegram байланыстырса ашылады", async () => {
  const s = await start(workspace());
  try {
    const g = await s.call("POST", "/api/auth/guest", {});
    assert.equal(g.status, 200);
    assert.equal(g.body.user.guest, true);
    assert.equal(g.body.user.isOwner, false);
    assert.match(g.body.user.nick, /^Қонақ-\d{4}$/);
    assert.equal(g.body.user.tickets, 0);
    assert.equal(JSON.stringify(g.body).includes("guest.invalid"), false, "ішкі адрес браузерге шықпайды");
    const auth = s.auth(g.body.token);

    // Сессия жұмыс істейді, профильді өзгерте алады
    assert.equal((await s.call("GET", "/api/me", undefined, auth)).body.user.id, g.body.user.id);
    const nick = await s.call("PUT", "/api/me", { nick: "Ойыншы" }, auth);
    assert.equal(nick.status, 200);
    assert.equal(nick.body.user.nick, "Ойыншы");

    // Билет, рулетка, ұтыс ойыны, сатып алу — қонаққа жабық
    const data = (await s.call("GET", "/api/data")).body;
    const blocked = [
      ["POST", "/api/me/daily", {}],
      ["POST", "/api/wheel/spin", { requestId: "a".repeat(24) }],
      ["POST", "/api/orders", { items: [{ id: data.products[0].id, qty: 1 }], method: "kaspi", receipt: "123456" }]
    ];
    if (data.giveaways[0]) blocked.push(["POST", `/api/giveaways/${data.giveaways[0].id}/enter`, {}]);
    for (const [m, p, b] of blocked) {
      const r = await s.call(m, p, b, auth);
      assert.equal(r.status, 403, p);
      assert.equal(r.body.error, "guest_limited", p);
    }
    for (const p of ["/api/vip/trial", "/api/vip/orders"]) {
      assert.notEqual((await s.call("POST", p, {}, auth)).status, 200, p);
    }

    // Telegram байланыстырса — толық аккаунт, сол ID сақталады
    const link = await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("C"), link: true }, auth);
    assert.equal(link.status, 200);
    assert.equal(link.body.user.id, g.body.user.id);
    assert.equal(link.body.user.guest, false);
    assert.equal(link.body.user.linked.telegram, true);
    const daily = await s.call("POST", "/api/me/daily", {}, auth);
    assert.equal(daily.status, 200);
    assert.equal(daily.body.user.tickets, 1);
  } finally { await s.stop(); }
});

test("қонақ: бір IP-ден сағатына 5-тен көп ашылмайды", async () => {
  const s = await start(workspace());
  try {
    for (let i = 0; i < 5; i++) assert.equal((await s.call("POST", "/api/auth/guest", {})).status, 200);
    const sixth = await s.call("POST", "/api/auth/guest", {});
    assert.equal(sixth.status, 429);
    assert.equal(sixth.body.error, "too_many");
    // GET әдісімен аккаунт ашылмайды
    assert.notEqual((await s.call("GET", "/api/auth/guest")).status, 200);
  } finally { await s.stop(); }
});
