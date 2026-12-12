// Растау терезесі: браузердің confirm()/prompt() терезелері қайта қосылмауы және әр шақыру жауапты күтуі керек.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const html = fs.readFileSync(path.join(__dirname, "..", "public", "index.html"), "utf8");

test("браузердің confirm() және prompt() терезелері қолданылмайды", () => {
  const code = html.replace(/^\s*\/\/.*$/gm, "");
  assert.equal((code.match(/(?<![\w.])(?:window\.)?(?:confirm|prompt)\(/g) || []).length, 0);
});

test("ask(): жауапсыз шақыру жоқ (күтілмесе, әрекет растаусыз орындалып кетер еді)", () => {
  const calls = [...html.matchAll(/(.{0,9})(?<![\w.])ask\(/g)]
    .filter(m => !m[1].endsWith("function ") && !m[1].endsWith("danger)=>")); // функцияның өз анықтамалары
  assert.ok(calls.length + (html.match(/await askForm\(/g) || []).length >= 25);
  for (const m of calls) {
    const tail = html.slice(m.index, m.index + 120);
    assert.ok(m[1].endsWith("await ") || /\.then\(yes=>yes&&/.test(tail), "күтілмеген: " + tail);
  }
});

// index.html ішінен бір функцияны алып, бөлек іске қосады
const pick = (from, to) => { const i = html.indexOf(from); assert.ok(i >= 0, from); return html.slice(i, html.indexOf(to, i)); };

test("askForm(): әр шақыру жауапты күтеді, себеп өрісі бос болмайды", () => {
  const calls = [...html.matchAll(/(.{6})askForm\(/g)];
  assert.ok(calls.length >= 8);
  for (const m of calls) assert.equal(m[1], "await ", html.slice(m.index, m.index + 80));
  assert.equal(new Function("tri", pick("const askReason=", "\n") + ";return askReason().min")(x => x), 3);
  assert.equal((html.match(/askReason\(0/g) || []).length, 0);
});

test("gdBusy(): ауыстыру тізімі сервердегі a782_bracket_guild_busy ережесіне сай", () => {
  const gdBusy = new Function(pick("function gdBusy(t){", "function gdFxAdminHtml(") + ";return gdBusy")();
  const f = (br, bs, a_id, b_id, status, score_a, score_b) => ({ br, bs, a_id, b_id, status, score_a, score_b, bracket_size: 8 });
  const busy = (fixtures, byes) => [...gdBusy({ fixtures, meta: { byes: byes || [] } })].sort().join("");
  assert.equal(busy([f(1, 0, "A", "B", "scheduled")]), "AB", "ойналмаған матч");
  assert.equal(busy([f(1, 0, "A", "B", "cancelled")]), "", "болдырылмаған матч есептелмейді");
  assert.equal(busy([f(1, 0, "A", "B", "confirmed", 2, 1)]), "A", "жеңімпаз келесі турды күтеді, жеңілген бос");
  assert.equal(busy([f(1, 0, "A", "B", "confirmed", 1, 2), f(2, 0, "B", "C", "confirmed", 0, 3)]), "C", "келесі матчы өтсе, босайды");
  assert.equal(busy([f(1, 0, "A", "B", "confirmed", 2, 1), f(2, 0, "A", "C", "cancelled")]), "A", "келесі матч болдырылмаса, әлі күтуде");
  assert.equal(busy([f(3, 0, "A", "B", "confirmed", 2, 1)]), "", "финалдан кейін күту жоқ");
  assert.equal(busy([f(1, 1, "A", "B", "cancelled")], [{ slot: 0, guild: { id: "Z" } }]), "Z", "BYE алған гильдия бос емес");
  assert.equal(busy([]), "", "торсыз турнир");
});
