// GOOGLE / APPLE АРҚЫЛЫ КІРУ — ID-токенді тексеру (OpenID Connect)
//
// Қалай жұмыс істейді:
// 1. Браузер ойыншыны Google-дың (не Apple-дың) кіру бетіне жібереді.
// 2. Ойыншы кірген соң Google оны сайтқа "ID-токенмен" қайтарады. Бұл — Google қол қойған қысқа мәтін:
//    "бұл адам Google-да мына ID-мен (sub) кірді, поштасы мынау".
// 3. Сервер сол қолтаңбаны Google-дың ашық кілттерімен (JWKS) тексереді. Қолтаңба дұрыс болса ғана
//    токенге сенеміз. Құпия кілт (client secret) керек емес: тек тексеру жасаймыз.
//
// Сыртқы пакет қолданылмайды: Node-тың өз crypto модулі жеткілікті.
"use strict";
const crypto = require("crypto");

const PROVIDERS = {
  google: {
    issuers: ["https://accounts.google.com", "accounts.google.com"],
    jwks: "https://www.googleapis.com/oauth2/v3/certs"
  },
  apple: {
    issuers: ["https://appleid.apple.com"],
    jwks: "https://appleid.apple.com/auth/keys"
  }
};

const b64json = part => JSON.parse(Buffer.from(part, "base64url").toString("utf8"));
const fail = code => { const e = new Error(code); e.status = 401; e.code = code; throw e; };

function createVerifier({ clientIds = {}, fetchImpl = globalThis.fetch, now = () => Date.now() } = {}) {
  // Ашық кілттер 1 сағат кэште тұрады. Белгісіз кілт (kid) келсе — қайта жүктейміз, бірақ минутына бір реттен жиі емес.
  const cache = new Map(); // provider -> { keys: Map(kid -> KeyObject), at, triedAt }
  // Бір токенді екі рет қолдануға болмайды (ұрланған токенді қайта жіберуден қорғаныс)
  const used = new Map(); // sha256(token) -> exp (ms)

  async function loadKeys(provider, force) {
    const conf = PROVIDERS[provider];
    let entry = cache.get(provider);
    const t = now();
    if (entry && !force && t - entry.at < 36e5) return entry.keys;
    if (entry && force && t - entry.triedAt < 60e3) return entry.keys;
    if (entry) entry.triedAt = t;
    const res = await fetchImpl(conf.jwks, { signal: AbortSignal.timeout(8000) });
    if (!res.ok) { const e = new Error("oidc_unavailable"); e.status = 503; e.code = "oidc_unavailable"; throw e; }
    const body = await res.json();
    const keys = new Map();
    for (const jwk of Array.isArray(body?.keys) ? body.keys : []) {
      if (jwk?.kty !== "RSA" || typeof jwk.kid !== "string") continue;
      try { keys.set(jwk.kid, crypto.createPublicKey({ key: { kty: "RSA", n: jwk.n, e: jwk.e }, format: "jwk" })); } catch {}
    }
    cache.set(provider, { keys, at: t, triedAt: t });
    return keys;
  }

  // idToken — Google/Apple берген токен, nonce — браузер кіру алдында жасаған кездейсоқ мән
  async function verify(provider, idToken, nonce) {
    const conf = PROVIDERS[provider];
    const clientId = clientIds[provider];
    if (!conf || !clientId) { const e = new Error("oidc_disabled"); e.status = 404; e.code = "oidc_disabled"; throw e; }
    if (typeof idToken !== "string" || idToken.length > 4096) fail("invalid_oidc_token");
    if (typeof nonce !== "string" || !/^[a-f0-9]{32,64}$/.test(nonce)) fail("invalid_oidc_token");
    const parts = idToken.split(".");
    if (parts.length !== 3) fail("invalid_oidc_token");
    let header, claims;
    try { header = b64json(parts[0]); claims = b64json(parts[1]); } catch { fail("invalid_oidc_token"); }
    // Тек RS256: "alg: none" сияқты айлалар өтпейді
    if (header?.alg !== "RS256" || typeof header.kid !== "string") fail("invalid_oidc_token");

    let keys = await loadKeys(provider, false);
    if (!keys.has(header.kid)) keys = await loadKeys(provider, true);
    const key = keys.get(header.kid);
    if (!key) fail("invalid_oidc_token");
    const signed = Buffer.from(parts[0] + "." + parts[1]);
    const ok = crypto.verify("RSA-SHA256", signed, key, Buffer.from(parts[2], "base64url"));
    if (!ok) fail("invalid_oidc_token");

    // Қолтаңба дұрыс. Енді мазмұнын тексереміз:
    const t = Math.floor(now() / 1000);
    const aud = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (!conf.issuers.includes(claims.iss)) fail("invalid_oidc_token");            // кім берді
    if (!aud.includes(clientId)) fail("invalid_oidc_token");                        // біздің сайтқа берілді ме
    if (!(claims.exp > t - 60)) fail("invalid_oidc_token");                          // мерзімі өтпеген
    if (!(claims.iat <= t + 60) || t - claims.iat > 600) fail("invalid_oidc_token"); // жаңа ғана берілген (10 мин)
    if (claims.nonce !== nonce) fail("invalid_oidc_token");                          // дәл осы браузердің сұрауы
    if (typeof claims.sub !== "string" || !claims.sub || claims.sub.length > 255) fail("invalid_oidc_token");

    const hash = crypto.createHash("sha256").update(idToken).digest("hex");
    for (const [h, exp] of used) if (exp < now()) used.delete(h);
    if (used.has(hash)) fail("invalid_oidc_token");
    used.set(hash, Math.max(claims.exp * 1000, now() + 600e3));

    const verified = claims.email_verified === true || claims.email_verified === "true";
    return {
      provider,
      sub: claims.sub,
      email: verified && typeof claims.email === "string" ? claims.email.trim().toLowerCase().slice(0, 120) : "",
      name: typeof claims.name === "string" ? claims.name : ""
    };
  }

  return { verify };
}

module.exports = { createVerifier, PROVIDERS };
