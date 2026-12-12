// Қауіпсіздік инциденті (2026-12): ашық /api/data Kaspi нөмірі мен промокодтар тізімін бермеуі керек.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { workspace, start, readData, writeData } = require("./support/server.cjs");

const KASPI = "4400 0000 1111 2222";
test("/api/data: Kaspi мен промокод тізімі жоқ; Kaspi тек кірген қолданушыға, промокодтар тек Owner+PIN-ге", async () => {
  const dir = workspace();
  const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
  let s = await start(dir);
  await s.call("POST", "/api/register", owner); await s.stop();
  const d = readData(dir); d.owner = { ...d.owner, kaspi: KASPI }; d.coupons = { SECRET50: 50, A782: 10 }; writeData(dir, d);
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456" });
  try {
    const pub = await s.call("GET", "/api/data");
    assert.equal(pub.status, 200);
    assert.ok(!pub.text.includes("4400") && !pub.text.includes("SECRET50"), "ашық жауапта Kaspi мен промокод жоқ");
    assert.equal(pub.body.coupons, undefined); assert.equal(pub.body.owner.kaspi, undefined);
    assert.equal(pub.body.owner.kaspiSet, true, "тек «Kaspi бар» белгісі");
    assert.ok(pub.body.owner.name !== undefined && Array.isArray(pub.body.vipPlans), "ашық мазмұн сақталды");
    assert.equal((await s.call("GET", "/api/pay-info")).status, 401, "кірмеген адамға Kaspi жоқ");
    const u = (await s.call("POST", "/api/register", { email: "p@example.com", password: "player-pass-1", nick: "P" })).body.token;
    assert.equal((await s.call("GET", "/api/pay-info", undefined, s.auth(u))).body.kaspi, KASPI, "төлеу үшін кірген қолданушыға");
    assert.equal((await s.call("GET", "/api/admin/coupons")).status, 403);
    assert.equal((await s.call("GET", "/api/admin/coupons", undefined, s.auth(u))).status, 403, "қарапайым қолданушыға жоқ");
    const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
    assert.equal((await s.call("GET", "/api/admin/coupons", undefined, o)).status, 403, "PIN-сіз Owner-ге де жоқ");
    const admin = { ...o, "x-admin-token": (await s.call("POST", "/api/admin/login", { pin: "123456" }, o)).body.token };
    assert.deepEqual((await s.call("GET", "/api/admin/coupons", undefined, admin)).body.coupons, { SECRET50: 50, A782: 10 });
  } finally { await s.stop(); }
});
