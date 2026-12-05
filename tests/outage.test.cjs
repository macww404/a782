// Тұрақтылық: Supabase уақытша қолжетімсіз болса, гильдия бөлімі ғана қате береді, қалған сайт істейді
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { workspace, start } = require("./support/server.cjs");

test("Supabase қолжетімсіз: гильдия API түсінікті қате береді, басты бет пен кіру істейді", async () => {
  const dir = workspace();
  // 127.0.0.1:9 — ешкім тыңдамайтын порт (желіге шықпайды)
  const s = await start(dir, { SUPABASE_URL: "http://127.0.0.1:9", SUPABASE_SECRET_KEY: "local-test-not-a-key" });
  try {
    assert.equal((await s.call("GET", "/")).status, 200, "басты бет");
    const reg = await s.call("POST", "/api/register", { email: "u1@example.com", password: "test-pass-1", nick: "P1" });
    assert.equal(reg.status, 200, "тіркелу Supabase-сіз істейді");
    for (const path of ["/api/games/free-fire/rating", "/api/tournaments/demo-bracket", "/api/guilds/demo-alpha"]) {
      const r = await s.call("GET", path);
      assert.ok(r.status >= 500 && r.status < 600, `${path} → ${r.status}`);
      assert.ok(r.body && typeof r.body.error === "string", "JSON қате коды");
      assert.ok(!JSON.stringify(r.body).includes("local-test-not-a-key"), "кілт жауапқа шықпайды");
    }
    assert.equal((await s.call("GET", "/")).status, 200, "қатеден кейін де сервер тірі");
  } finally { await s.stop(); }
});
