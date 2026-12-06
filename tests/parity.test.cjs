// Parity: сол деректер JSONBin/файл режимінде және Supabase режимінде бірдей API жауаптарын береді.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");

const DB = "a782_parity_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const canon = v => Array.isArray(v) ? "[" + v.map(canon).join(",") + "]"
  : v && typeof v === "object" ? "{" + Object.keys(v).sort().map(k => JSON.stringify(k) + ":" + canon(v[k])).join(",") + "}" : JSON.stringify(v);
const U = n => ({ email: `par${n}@example.com`, password: "test-pass-" + n, nick: "Par" + n });

async function snapshot(s) {
  const out = { data: (await s.call("GET", "/api/data")).body };
  for (const n of [1, 2]) {
    const l = await s.call("POST", "/api/login", U(n));
    assert.equal(l.status, 200);
    out["me" + n] = (await s.call("GET", "/api/me", undefined, s.auth(l.body.token))).body;
    out["orders" + n] = (await s.call("GET", "/api/orders", undefined, s.auth(l.body.token))).body;
  }
  return out;
}

test.after(() => { if (ready) pg.dropDb(DB); });

test("Файл режимі мен Supabase режимі: /api/data, /api/me, /api/orders бірдей", opts, async () => {
  const dir = workspace();
  let s = await start(dir);
  for (const n of [1, 2]) assert.equal((await s.call("POST", "/api/register", U(n))).status, 200);
  const l = await s.call("POST", "/api/login", U(1));
  assert.equal((await s.call("POST", "/api/wheel/spin", { requestId: "rq-" + "p".repeat(20) }, s.auth(l.body.token))).status, 200);
  assert.equal((await s.call("PUT", "/api/me", { bio: "Сәлем", mc: "Steve" }, s.auth(l.body.token))).status, 200);
  await s.stop();
  s = await start(dir);
  const fileSnap = await snapshot(s);
  await s.stop();
  const doc = fs.readFileSync(path.join(dir, "data.json"), "utf8");
  fs.rmSync(path.join(dir, "data.json"));
  const r = sql(`set role service_role; select public.a782_site_import('${doc.replace(/'/g, "''")}'::jsonb, '${crypto.createHash("sha256").update(doc).digest("hex")}')`);
  assert.ok(!r.error, JSON.stringify(r.error));
  s = await start(dir, { SITE_STORE: "", SUPABASE_URL: "https://abcdefghijklmnopqrst.supabase.co", SUPABASE_SECRET_KEY: "local-test-key", PG_TEST_DB: DB });
  try {
    const supaSnap = await snapshot(s);
    assert.equal(canon(supaSnap), canon(fileSnap));
  } finally { await s.stop(); }
});
