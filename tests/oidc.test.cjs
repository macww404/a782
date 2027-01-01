// Google / Apple арқылы кіру: токенді тексеру, жаңа аккаунт, байланыстыру, қауіпсіздік
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const { createVerifier } = require("../lib/oidc");
const { workspace, start, tgKey } = require("./support/server.cjs");

const GOOGLE_ID = "1234567890-abc.apps.googleusercontent.com";
const APPLE_ID = "com.a782.web";
const { privateKey, publicKey } = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
const other = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
const JWKS = JSON.stringify({ keys: [{ ...publicKey.export({ format: "jwk" }), kid: "k1", alg: "RS256", use: "sig" }] });
const b64 = o => Buffer.from(JSON.stringify(o)).toString("base64url");
const NONCE = "ab".repeat(16);
let seq = 0;
function token(claims = {}, { key = privateKey, kid = "k1", alg = "RS256" } = {}) {
  const now = Math.floor(Date.now() / 1000);
  const body = { iss: "https://accounts.google.com", aud: GOOGLE_ID, sub: "g-1", email: "player@gmail.com", email_verified: true,
    name: "Google Player", iat: now, exp: now + 3600, nonce: NONCE, jti: String(++seq), ...claims };
  const head = b64({ alg, kid, typ: "JWT" }) + "." + b64(body);
  return head + "." + crypto.sign("RSA-SHA256", Buffer.from(head), key).toString("base64url");
}

test("lib/oidc: дұрыс токен өтеді, жалғандары өтпейді", async () => {
  const v = createVerifier({ clientIds: { google: GOOGLE_ID }, fetchImpl: async () => new Response(JWKS) });
  const ok = await v.verify("google", token(), NONCE);
  assert.deepEqual(ok, { provider: "google", sub: "g-1", email: "player@gmail.com", name: "Google Player" });
  const bad = async (t, nonce = NONCE) => assert.rejects(v.verify("google", t, nonce), e => e.code === "invalid_oidc_token");
  await bad(token({}, { key: other.privateKey }));             // басқа кілтпен қол қойылған
  await bad(token({ aud: "someone-else.apps.googleusercontent.com" })); // басқа сайтқа берілген
  await bad(token({ iss: "https://evil.example" }));
  await bad(token({ exp: Math.floor(Date.now() / 1000) - 600 }));  // мерзімі өткен
  await bad(token({ iat: Math.floor(Date.now() / 1000) - 3000 })); // ескі
  await bad(token(), "cd".repeat(16));                           // nonce сәйкес емес
  await bad(token({}, { kid: "nope" }));
  const none = b64({ alg: "none", kid: "k1" }) + "." + b64({ sub: "x" }) + ".";
  await bad(none);
  const once = token({ sub: "g-2" });
  await v.verify("google", once, NONCE);
  await bad(once);                                               // бір токен екі рет қолданылмайды
  const unverified = await v.verify("google", token({ email_verified: false }), NONCE);
  assert.equal(unverified.email, "");                            // расталмаған пошта сақталмайды
  await assert.rejects(v.verify("apple", token(), NONCE), e => e.code === "oidc_disabled");
});

test("сайт: Google/Apple айнымалысыз батырма жоқ, кіру өшік", async () => {
  const s = await start(workspace(), { TEST_JWKS: JWKS });
  try {
    assert.deepEqual((await s.call("GET", "/api/data")).body.auth, { google: null, apple: null });
    const r = await s.call("POST", "/api/auth/oidc", { provider: "google", idToken: token(), nonce: NONCE });
    assert.equal(r.status, 404);
  } finally { await s.stop(); }
});

test("сайт: Google арқылы кіру, байланыстыру, Apple өшік", async () => {
  const s = await start(workspace(), { TEST_JWKS: JWKS, GOOGLE_CLIENT_ID: GOOGLE_ID });
  try {
    assert.deepEqual((await s.call("GET", "/api/data")).body.auth, { google: GOOGLE_ID, apple: null });
    const login = (claims, headers, extra = {}) => s.call("POST", "/api/auth/oidc", { provider: "google", idToken: token(claims), nonce: NONCE, ...extra }, headers);

    // Жаңа ойыншы: аккаунт ашылады, Owner емес, екінші рет сол аккаунтқа кіреді
    const a = await login({ sub: "new-1" });
    assert.equal(a.status, 200);
    assert.equal(a.body.user.nick, "Google Player");
    assert.equal(a.body.user.isOwner, false);
    assert.deepEqual(a.body.user.linked, { telegram: false, google: true, apple: false });
    assert.equal(JSON.stringify(a.body).includes("new-1"), false, "Google ID браузерге шықпайды");
    const again = await login({ sub: "new-1" });
    assert.equal(again.body.user.id, a.body.user.id);

    // Apple әлі өшік
    const ap = await s.call("POST", "/api/auth/oidc", { provider: "apple", idToken: token({ iss: "https://appleid.apple.com", aud: APPLE_ID }), nonce: NONCE });
    assert.equal(ap.status, 404);

    // Telegram ойыншысы профилінен Google-ды байланыстырады, кейін Google-мен сол аккаунтқа кіреді
    const tg = await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("A") });
    const tgAuth = s.auth(tg.body.token);
    const link = await login({ sub: "tg-google", email: "tgplayer@gmail.com" }, tgAuth, { link: true });
    assert.equal(link.status, 200);
    assert.equal(link.body.user.id, tg.body.user.id);
    assert.deepEqual(link.body.user.linked, { telegram: true, google: true, apple: false });
    const viaGoogle = await login({ sub: "tg-google" });
    assert.equal(viaGoogle.body.user.id, tg.body.user.id);

    // Бір Google екі аккаунтқа байланбайды
    const tg2 = await s.call("POST", "/api/telegram/login", { identifier: "x", key: tgKey("B") });
    const steal = await login({ sub: "tg-google" }, s.auth(tg2.body.token), { link: true });
    assert.equal(steal.status, 409);
    assert.equal(steal.body.error, "oidc_already_linked");
    // Байланыстыру тек кірген ойыншыға
    assert.equal((await login({ sub: "anon-link" }, {}, { link: true })).status, 401);

    // Ескі (құпиясөзді) аккаунттың поштасымен автоматты біріктіру жоқ
    await s.call("POST", "/api/register", { email: "old@gmail.com", password: "secret-1", nick: "Old" });
    const clash = await login({ sub: "old-g", email: "old@gmail.com" });
    assert.equal(clash.status, 409);
    assert.equal(clash.body.error, "email_account_exists");

    // Жалған токен
    const forged = await s.call("POST", "/api/auth/oidc", { provider: "google", idToken: token({}, { key: other.privateKey }), nonce: NONCE });
    assert.equal(forged.status, 401);
    // Клиент тексерілген деректі өзі жібере алмайды
    const spoof = await s.call("POST", "/api/auth/oidc", { provider: "google", idToken: "x.y.z", nonce: NONCE, sub: "tg-google" });
    assert.equal(spoof.status, 401);
  } finally { await s.stop(); }
});

test("сайт: APPLE_CLIENT_ID қойылса ғана Apple қосылады", async () => {
  const s = await start(workspace(), { TEST_JWKS: JWKS, APPLE_CLIENT_ID: APPLE_ID });
  try {
    assert.deepEqual((await s.call("GET", "/api/data")).body.auth, { google: null, apple: APPLE_ID });
    const r = await s.call("POST", "/api/auth/oidc", { provider: "apple", nonce: NONCE,
      idToken: token({ iss: "https://appleid.apple.com", aud: APPLE_ID, sub: "apple-1", email: undefined, name: undefined }) });
    assert.equal(r.status, 200);
    assert.equal(r.body.user.nick, "Player");
    assert.deepEqual(r.body.user.linked, { telegram: false, google: false, apple: true });
  } finally { await s.stop(); }
});
