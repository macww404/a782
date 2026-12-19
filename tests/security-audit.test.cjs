// Stage 2 қауіпсіздік аудиті: header-лер, CORS, ашық прокси шектері, спамға қарсы шектер, қате жауаптары.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { workspace, start } = require("./support/server.cjs");

const user = n => ({ email: `audit${n}@example.com`, password: "audit-pass-" + n, nick: "Audit" + n });

test("header-лер: CSP (object/base/form/frame), nosniff, iframe тыйымы; CORS ашылмайды", async () => {
  const s = await start(workspace());
  try {
    for (const path of ["/", "/api/data"]) {
      const r = await fetch(s.base + path, { headers: { Origin: "https://evil.example" } });
      const csp = r.headers.get("content-security-policy") || "";
      for (const d of ["object-src 'none'", "base-uri 'self'", "form-action 'self'", "frame-ancestors 'none'"]) assert.ok(csp.includes(d), path + " " + d);
      assert.equal(r.headers.get("x-content-type-options"), "nosniff");
      assert.equal(r.headers.get("x-frame-options"), "DENY");
      assert.equal(r.headers.get("access-control-allow-origin"), null, "бөтен сайтқа CORS рұқсаты жоқ");
    }
    const pre = await fetch(s.base + "/api/me", { method: "OPTIONS", headers: { Origin: "https://evil.example", "Access-Control-Request-Method": "PUT" } });
    assert.equal(pre.headers.get("access-control-allow-origin"), null, "preflight рұқсат бермейді");
  } finally { await s.stop(); }
});

test("ашық прокси шектері: /api/translate (60/10 мин) және /api/mc/* (180/10 мин) IP бойынша", async () => {
  const s = await start(workspace());
  try {
    const tr = () => s.call("GET", "/api/translate?from=kk&to=kk&text=x");
    for (let i = 0; i < 60; i++) assert.equal((await tr()).status, 200);
    assert.equal((await tr()).status, 429, "аударма квотасын сыртқа жұмсатпайды");
    const mc = () => s.call("GET", "/api/mc/search?page=999999999");
    for (let i = 0; i < 180; i++) assert.notEqual((await mc()).status, 429);
    assert.equal((await mc()).status, 429, "Modrinth/CurseForge кілтінің квотасы қорғалған");
  } finally { await s.stop(); }
});

test("спамға қарсы: тапсырыс 10/сағ, профиль өзгерту 30/10 мин (әр қолданушыға бөлек)", async () => {
  const s = await start(workspace());
  try {
    const a = s.auth((await s.call("POST", "/api/register", user(1))).body.token);
    const b = s.auth((await s.call("POST", "/api/register", user(2))).body.token);
    for (let i = 0; i < 10; i++) assert.equal((await s.call("POST", "/api/orders", { items: [] }, a)).status, 400, "бос себет");
    assert.equal((await s.call("POST", "/api/orders", { items: [] }, a)).status, 429);
    assert.equal((await s.call("POST", "/api/vip/orders", { planId: "x" }, a)).status, 429, "VIP тапсырыс та сол шекте");
    assert.equal((await s.call("POST", "/api/orders", { items: [] }, b)).status, 400, "басқа қолданушыға әсер етпейді");
    for (let i = 0; i < 30; i++) assert.equal((await s.call("PUT", "/api/me", { nick: "Audit1" }, a)).status, 200);
    assert.equal((await s.call("PUT", "/api/me", { nick: "Audit1" }, a)).status, 429);
  } finally { await s.stop(); }
});

test("қате жауаптары: стек, жол, SQL мәтіні шықпайды; белгісіз маршрут — 404 JSON", async () => {
  const s = await start(workspace());
  try {
    const bad = await fetch(s.base + "/api/login", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{bad json" });
    const t = await bad.text();
    assert.ok(bad.status >= 400 && bad.status < 500, String(bad.status));
    assert.ok(!/at |\/Users\/|node_modules|SyntaxError|stack/i.test(t), "ішкі ақпарат жоқ: " + t);
    const nf = await s.call("GET", "/api/../../etc/passwd");
    assert.ok([400, 404].includes(nf.status));
    assert.equal((await s.call("GET", "/server.js")).status, 404);
    assert.equal((await s.call("GET", "/data.json")).status, 404);
    assert.equal((await s.call("GET", "/.env")).status, 404);
  } finally { await s.stop(); }
});

test("дизайн файлдары: тек /assets/ui.css беріледі, басқа жол 404", async () => {
  const s = await start(workspace());
  try {
    const r = await fetch(s.base + "/assets/ui.css");
    assert.equal(r.status, 200);
    assert.match(r.headers.get("content-type"), /^text\/css/);
    assert.ok((await r.text()).includes('data-ui="pro"'));
    const etag = r.headers.get("etag");
    assert.equal((await fetch(s.base + "/assets/ui.css", { headers: { "If-None-Match": etag } })).status, 304);
    for (const bad of ["/assets/", "/assets/x.css", "/assets/..%2fserver.js", "/public/assets/ui.css"]) assert.equal((await fetch(s.base + bad)).status, 404, bad);
    assert.equal((await fetch(s.base + "/assets/ui.css", { method: "POST" })).status, 405);
  } finally { await s.stop(); }
});

test("UI kit файлдары: тек тізімдегі kit.css, kit.js, vendor/rough-notation.js беріледі", async () => {
  const s = await start(workspace());
  try {
    for (const [url, type] of [["/assets/kit.css", /^text\/css/], ["/assets/kit.js", /^text\/javascript/], ["/assets/vendor/rough-notation.js", /^text\/javascript/]]) {
      const r = await fetch(s.base + url);
      assert.equal(r.status, 200, url);
      assert.match(r.headers.get("content-type"), type, url);
      const body = await r.text();
      assert.ok(body.length > 1000, url);
      assert.equal((await fetch(s.base + url, { headers: { "If-None-Match": r.headers.get("etag") } })).status, 304, url);
      assert.equal((await fetch(s.base + url, { method: "POST" })).status, 405, url);
    }
    // Лицензия ескертпелері файлдың ішінде қалады
    assert.match(await (await fetch(s.base + "/assets/kit.js")).text(), /Commons Clause/);
    assert.match(await (await fetch(s.base + "/assets/vendor/rough-notation.js")).text(), /MIT License/);
    for (const bad of ["/assets/vendor/", "/assets/vendor/x.js", "/assets/kit.min.js", "/assets/vendor/..%2f..%2fserver.js"]) assert.equal((await fetch(s.base + bad)).status, 404, bad);
    const html = await (await fetch(s.base + "/")).text();
    assert.ok(html.includes('href="/assets/kit.css"') && html.includes('src="/assets/kit.js"'));
  } finally { await s.stop(); }
});

test("бренд аватары мен ойын иконкалары: тек тізімдегі webp беріледі, gzip-сіз, басқа жол 404", async () => {
  const s = await start(workspace());
  try {
    const games = ["mc", "so2", "coc", "ff", "roblox", "brawl", "blackrussia"].flatMap(id => [96, 192].map(n => `/assets/games/${id}-${n}.webp`));
    for (const url of ["/assets/brand/a782-avatar-96.webp", "/assets/brand/a782-avatar-192.webp", ...games]) {
      const r = await fetch(s.base + url, { headers: { "Accept-Encoding": "gzip" } });
      assert.equal(r.status, 200, url);
      assert.equal(r.headers.get("content-type"), "image/webp", url);
      assert.equal(r.headers.get("content-encoding"), null, url);
      const buf = Buffer.from(await r.arrayBuffer());
      assert.equal(buf.subarray(0, 4).toString("latin1"), "RIFF", url);
      assert.equal(buf.subarray(8, 12).toString("latin1"), "WEBP", url);
      assert.equal((await fetch(s.base + url, { headers: { "If-None-Match": r.headers.get("etag") } })).status, 304, url);
      assert.equal((await fetch(s.base + url, { method: "POST" })).status, 405, url);
    }
    for (const bad of ["/assets/brand/", "/assets/brand/x.webp", "/assets/brand/a782-src.webp", "/assets/brand/..%2f..%2fserver.js",
      "/assets/games/", "/assets/games/mc.webp", "/assets/games/mc-512.webp", "/assets/games/x-96.webp", "/assets/games/..%2f..%2fserver.js"]) assert.equal((await fetch(s.base + bad)).status, 404, bad);
  } finally { await s.stop(); }
});

test("VIP жабық (VIP_PUBLIC жоқ): жаңа сынақ пен тапсырыс 404, басқа функция жұмыс істейді", async () => {
  const s = await start(workspace(), { VIP_PUBLIC: "" });
  try {
    const a = s.auth((await s.call("POST", "/api/register", user(9))).body.token);
    assert.equal((await s.call("POST", "/api/vip/trial", {}, a)).status, 404);
    assert.equal((await s.call("POST", "/api/vip/orders", { planId: "x" }, a)).status, 404);
    assert.equal((await s.call("GET", "/api/me", undefined, a)).status, 200);
    assert.equal((await s.call("GET", "/api/orders", undefined, a)).status, 200);
  } finally { await s.stop(); }
});
