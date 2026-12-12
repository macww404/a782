// Растау терезесі: браузердің confirm() терезесі қайта қосылмауы және әр шақыру жауапты күтуі керек.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const html = fs.readFileSync(path.join(__dirname, "..", "public", "index.html"), "utf8");

test("браузердің confirm() терезесі қолданылмайды", () => {
  const code = html.replace(/^\s*\/\/.*$/gm, "");
  assert.equal((code.match(/(?<![\w.])(?:window\.)?confirm\(/g) || []).length, 0);
});

test("ask(): жауапсыз шақыру жоқ (күтілмесе, әрекет растаусыз орындалып кетер еді)", () => {
  const calls = [...html.matchAll(/(.{0,9})(?<![\w.])ask\(/g)].filter(m => !m[1].endsWith("function "));
  assert.ok(calls.length >= 25);
  for (const m of calls) {
    const tail = html.slice(m.index, m.index + 120);
    assert.ok(m[1].endsWith("await ") || /\.then\(yes=>yes&&/.test(tail), "күтілмеген: " + tail);
  }
});
