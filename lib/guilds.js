"use strict";
// ГИЛЬДИЯ API (2-кезең). Деректер тек Supabase-те; JSONBin кезегін күттірмейді.
// Қауіпсіздік қағидасы: актор әрқашан сервер сессиясынан анықталады. Клиент жіберген account_id,
// telegram_id, actor_kind, owner мәндері ешқашан құқық бермейді. Әр әрекетті SQL функциясы қайта тексереді.
const crypto = require("crypto");
const { validateImage } = require("./images");

const BUCKET = "guild-media";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const SLUG = /^[a-z0-9]([a-z0-9-]{1,38}[a-z0-9])$/;
const GAME_SLUG = /^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$/;
const COLOR = /^#[0-9A-Fa-f]{6}$/;
const RESERVED = new Set(["mine", "applications", "manage", "new", "admin"]);
const TG_URL = /^https:\/\/t\.me\/[A-Za-z0-9_+\/-]{2,120}$/;
const SQL_STATUS = { "42501": [403, "forbidden"], P0002: [404, "not_found"], "23505": [409, "conflict"], P0001: [409, "state"],
  "23514": [400, "invalid"], "22023": [400, "invalid"], "23503": [400, "invalid_reference"], "42710": [409, "conflict"],
  "55000": [503, "storage_not_configured"] };
// Тек нақты Supabase жобасының хосты (жоба ref — 20 кіші әріп/сан)
const STORAGE_ORIGIN = /^https:\/\/[a-z0-9]{20}\.supabase\.co$/;

class ApiError extends Error { constructor(status, code) { super(code); this.status = status; this.code = code; } }
const fail = (status, code) => { throw new ApiError(status, code); };
const text = (v, max) => String(v ?? "").replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").trim().slice(0, max);
const optional = (v, re) => { const s = text(v, 200); if (!s) return ""; if (!re.test(s)) fail(400, "invalid"); return s; };

function readRaw(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = []; let size = 0; let done = false;
    const end = (err, val) => { if (done) return; done = true; clearTimeout(t); err ? reject(err) : resolve(val); };
    const t = setTimeout(() => { end(new ApiError(408, "request_timeout")); req.resume(); }, 20000);
    req.on("data", c => { size += c.length; if (size > limit) { end(new ApiError(413, "too_large")); req.resume(); } else chunks.push(c); });
    req.on("end", () => end(null, Buffer.concat(chunks)));
    req.on("error", () => end(new ApiError(400, "request_closed")));
    req.on("close", () => end(new ApiError(400, "request_closed")));
  });
}

function createGuildApi({ supabase, supabaseUrl, userFrom, isAdmin, clientIp, tooMany, count, readJson, log = console }) {
  const origin = String(supabaseUrl || "").replace(/\/+$/, "");
  const storageReady = STORAGE_ORIGIN.test(origin);
  if (supabase && !storageReady) log.error("guild media disabled: SUPABASE_URL is not https://<ref>.supabase.co");
  const publicPrefix = `${origin}/storage/v1/object/public/${BUCKET}/`;
  let catalogCache = null; // { at, data }
  const accountCache = new Map(); // site user id → { id, at }

  async function rpc(name, args) {
    if (!supabase) fail(503, "guilds_unavailable");
    const { data, error } = await supabase.rpc(name, args);
    if (error) {
      const mapped = SQL_STATUS[error.code];
      if (!mapped) log.error("guild rpc failed", name, error.code);
      fail(...(mapped || [500, "generic"]));
    }
    return data;
  }
  let catalogGen = 0;
  const invalidate = () => { catalogCache = null; catalogGen++; };

  // Сайт пайдаланушысы → Supabase аккаунты. Тек сервер сессиясындағы Telegram ID қолданылады.
  async function accountOf(user) {
    if (!user) fail(401, "auth");
    const tg = Number(user.telegramId);
    if (!Number.isSafeInteger(tg) || tg <= 0) fail(403, "telegram_required");
    const ck = user.id + ":" + tg;
    const hit = accountCache.get(ck);
    if (hit && Date.now() - hit.at < 60e3) return hit.id;
    const id = await rpc("a782_ensure_account", { p_telegram_id: tg, p_display_name: text(user.nick || "Player", 40) || "Player", p_legacy_site_id: String(user.id) });
    if (accountCache.size > 5000) accountCache.clear();
    accountCache.set(ck, { id, at: Date.now() });
    return id;
  }
  // Басқарушы: иесі (PIN + иесінің аккаунты) немесе осы гильдияның басшысы (SQL тексереді)
  async function manager(req, user) {
    if (isAdmin(req)) return { actor: null, kind: "owner" };
    return { actor: await accountOf(user), kind: "guild_leader" };
  }
  function limit(req, user, bucket, max, windowMs) {
    const key = `guild:${bucket}:${user ? "u" + user.id : "ip" + clientIp(req)}`;
    if (tooMany(key, max, windowMs)) fail(429, "rate_limited");
    count(key, windowMs);
  }
  const id = v => { const s = String(v || "").toLowerCase(); if (!UUID.test(s)) fail(400, "invalid"); return s; };

  async function catalog() {
    if (catalogCache && Date.now() - catalogCache.at < 30e3) return catalogCache.data;
    const gen = catalogGen;
    const data = (await rpc("a782_guild_catalog", {})) || [];
    if (gen === catalogGen) catalogCache = { at: Date.now(), data };
    return data;
  }
  function filterCatalog(list, url) {
    const game = text(url.searchParams.get("game"), 60).toLowerCase();
    const q = text(url.searchParams.get("q"), 60).toLowerCase();
    return list.filter(g => (!game || String(g.game).toLowerCase() === game) && (!q || String(g.name).toLowerCase().includes(q)));
  }

  // Тазалау кезегі (SQL): ескі файл SQL транзакциясында кезекке түседі, мұнда тек өшіріледі.
  // Қолданыстағы файлды SQL ешқашан бермейді; сәтсіз өшіру кідіріспен қайталанады.
  let draining = null;
  function drainMediaCleanup() {
    if (!supabase || !storageReady) return Promise.resolve(0);
    if (draining) return draining;
    draining = (async () => {
      let done = 0;
      for (let round = 0; round < 5; round++) {
        const jobs = (await rpc("a782_media_cleanup_claim", { p_limit: 20 })) || [];
        for (const j of jobs) {
          let ok = false, err = null;
          try {
            const { error } = await supabase.storage.from(BUCKET).remove([j.path]);
            ok = !error; err = error ? String(error.message || "remove_failed") : null;
          } catch (e) { err = String(e && e.message || "remove_failed"); }
          await rpc("a782_media_cleanup_result", { p_id: j.id, p_ok: ok, p_error: err });
          if (ok) done++;
        }
        if (jobs.length < 20) break;
      }
      return done;
    })().catch(e => { log.error("guild media cleanup run failed", e && e.code || ""); return 0; })
      .finally(() => { draining = null; });
    return draining;
  }
  async function enqueueCleanup(path, reason, delay) {
    try { await rpc("a782_media_cleanup_enqueue", { p_path: path, p_reason: reason, p_delay_seconds: delay }); }
    catch { log.error("guild media enqueue failed", path); }
  }
  if (supabase && storageReady) setInterval(() => { drainMediaCleanup(); }, 5 * 60e3).unref();
  async function uploadMedia(req, user, guildId, kind) {
    if (!storageReady) fail(503, "storage_not_configured");
    const who = await manager(req, user);
    await rpc("a782_require_manager", { p_guild: guildId, p_actor: who.actor, p_actor_kind: who.kind, p_op: "edit" });
    const buf = await readRaw(req, kind === "logo" ? 1024 * 1024 : 3 * 1024 * 1024);
    const check = validateImage(buf, kind);
    if (!check.ok) fail(400, "image_" + check.code);
    const path = `guilds/${guildId}/${kind}-${crypto.randomBytes(16).toString("hex")}.${check.info.ext}`;
    const up = await supabase.storage.from(BUCKET).upload(path, buf, { contentType: check.info.mime, upsert: false, cacheControl: "31536000" });
    if (up.error) fail(502, "upload_failed");
    try {
      await rpc("a782_set_guild_media", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: guildId, p_kind: kind, p_url: publicPrefix + path });
    } catch (e) {
      // Нақты бас тарту → бірден өшіріледі. Белгісіз нәтиже → 15 минуттан кейін; файл сол кезде қолданыста болса, SQL оны өшіруге бермейді.
      if (e.status && e.status < 500) await enqueueCleanup(path, "rejected", 0); else await enqueueCleanup(path, "uncertain", 900);
      drainMediaCleanup();
      throw e;
    }
    invalidate();
    await drainMediaCleanup(); // ескі файл
    return { url: publicPrefix + path, width: check.info.width, height: check.info.height };
  }

  async function myGuilds(account) {
    const { data, error } = await supabase.from("guild_members")
      .select("role, joined_at, guilds!inner(id, slug, name, game, logo_url, accent_color, status)")
      .eq("account_id", account).is("left_at", null);
    if (error) fail(500, "generic");
    return (data || []).filter(r => r.guilds && r.guilds.status !== "archived").map(r => ({ role: r.role, joinedAt: r.joined_at, ...r.guilds }));
  }

  async function body(req) { return readJson(req, 16 * 1024); }

  async function route(req, url) {
    const m = req.method; const p = url.pathname; const user = userFrom(req);
    let r;
    // --- Ашық оқу
    if (m === "GET" && p === "/api/guilds") {
      limit(req, null, "read", 120, 60e3);
      const list = await catalog();
      return [200, { guilds: filterCatalog(list, url), games: [...new Set(list.map(g => g.game))].sort() }];
    }
    if (m === "GET" && p === "/api/guilds/mine") {
      limit(req, user, "read", 120, 60e3);
      if (!user) fail(401, "auth");
      if (!Number(user.telegramId)) return [200, { linked: false, guilds: [] }];
      return [200, { linked: true, guilds: await myGuilds(await accountOf(user)) }];
    }
    if (m === "GET" && (r = p.match(/^\/api\/guilds\/([a-z0-9-]{3,40})$/)) && SLUG.test(r[1])) {
      limit(req, null, "read", 120, 60e3);
      let viewer = null;
      if (user && Number(user.telegramId) > 0) viewer = await accountOf(user);
      const profile = await rpc("a782_guild_profile", { p_slug: r[1], p_viewer: viewer });
      if (!profile) fail(404, "not_found");
      return [200, { guild: profile, canManage: isAdmin(req) || profile.viewer?.role === "leader" }];
    }
    // --- Ойыншы
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/([^/]+)\/apply$/))) {
      limit(req, user, "apply", 10, 36e5);
      const b = await body(req);
      const appId = await rpc("a782_apply_to_guild", { p_account: await accountOf(user), p_guild: id(r[1]), p_message: text(b.message, 300) });
      return [200, { ok: true, application: appId }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/applications\/([^/]+)\/withdraw$/))) {
      limit(req, user, "write", 30, 60e3);
      await rpc("a782_withdraw_application", { p_account: await accountOf(user), p_application: id(r[1]) });
      return [200, { ok: true }];
    }
    // --- Басшы немесе иесі
    if (m === "GET" && (r = p.match(/^\/api\/guilds\/([^/]+)\/manage$/))) {
      limit(req, user, "read", 120, 60e3);
      const who = await manager(req, user);
      return [200, await rpc("a782_guild_manage_view", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]) })];
    }
    if (m === "PUT" && (r = p.match(/^\/api\/guilds\/([^/]+)\/profile$/))) {
      limit(req, user, "write", 30, 60e3);
      const b = await body(req); const who = await manager(req, user);
      const name = text(b.name, 60); if (name.length < 2) fail(400, "invalid");
      await rpc("a782_update_guild_profile", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]), p_name: name,
        p_description: text(b.description, 1000), p_telegram_url: optional(b.telegramUrl, TG_URL), p_accent_color: optional(b.accentColor, COLOR) });
      invalidate(); return [200, { ok: true }];
    }
    if (m === "PUT" && (r = p.match(/^\/api\/guilds\/([^/]+)\/media\/(logo|banner)$/))) {
      limit(req, user, "upload", 10, 10 * 60e3);
      return [200, await uploadMedia(req, user, id(r[1]), r[2])];
    }
    if (m === "DELETE" && (r = p.match(/^\/api\/guilds\/([^/]+)\/media\/(logo|banner)$/))) {
      limit(req, user, "write", 30, 60e3);
      const who = await manager(req, user); const g = id(r[1]);
      await rpc("a782_set_guild_media", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: g, p_kind: r[2], p_url: null });
      invalidate(); await drainMediaCleanup(); return [200, { ok: true }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/applications\/([^/]+)\/decide$/))) {
      limit(req, user, "write", 60, 60e3);
      const b = await body(req); if (typeof b.approve !== "boolean") fail(400, "invalid");
      const who = await manager(req, user);
      await rpc("a782_decide_application", { p_actor: who.actor, p_actor_kind: who.kind, p_application: id(r[1]), p_approve: b.approve });
      invalidate(); return [200, { ok: true }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/([^/]+)\/members\/([^/]+)$/))) {
      limit(req, user, "write", 30, 60e3);
      const b = await body(req); if (!["promote", "demote", "remove"].includes(b.action)) fail(400, "invalid");
      const who = await manager(req, user);
      await rpc("a782_manage_member", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]), p_target: id(r[2]), p_action: b.action, p_reason: text(b.reason, 300) });
      invalidate(); return [200, { ok: true }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/([^/]+)\/transfer$/))) {
      limit(req, user, "transfer", 10, 60e3); // жеке санағыш: профиль өзгерістері басшылық беруді бұғаттамайды
      const b = await body(req); const who = await manager(req, user);
      const reason = text(b.reason, 300); if (reason.length < 3) fail(400, "reason_required");
      await rpc("a782_transfer_guild_leadership", { p_guild_id: id(r[1]), p_new_leader: id(b.accountId), p_actor: who.actor, p_actor_kind: who.kind, p_reason: reason });
      invalidate(); return [200, { ok: true }];
    }
    // --- Тек иесі
    if (p.startsWith("/api/admin/guild")) {
      if (!isAdmin(req)) fail(403, "forbidden");
      limit(req, user, "admin", 120, 60e3);
      if (m === "GET" && p === "/api/admin/guilds") return [200, { guilds: (await rpc("a782_admin_guild_list", {})) || [] }];
      if (m === "GET" && p === "/api/admin/guild-games") {
        const { data, error } = await supabase.from("games").select("slug, name, status").order("name");
        if (error) fail(500, "generic"); return [200, { games: data || [] }];
      }
      if (m === "POST" && p === "/api/admin/guild-games") {
        const b = await body(req); const slug = text(b.slug, 40); const name = text(b.name, 60);
        if (!GAME_SLUG.test(slug) || !name) fail(400, "invalid");
        const { error } = await supabase.from("games").insert({ slug, name });
        if (error) fail(...(SQL_STATUS[error.code] || [500, "generic"])); return [200, { ok: true }];
      }
      if (m === "POST" && p === "/api/admin/guilds") {
        const b = await body(req); const tg = Number(b.leaderTelegramId);
        if (!SLUG.test(text(b.slug, 40)) || RESERVED.has(text(b.slug, 40)) || text(b.name, 60).length < 2 || !Number.isSafeInteger(tg) || tg <= 0) fail(400, "invalid");
        const guild = await rpc("a782_create_guild", { p_actor: null, p_slug: text(b.slug, 40), p_name: text(b.name, 60), p_game: text(b.game, 60),
          p_description: text(b.description, 1000), p_telegram_url: optional(b.telegramUrl, TG_URL), p_accent_color: optional(b.accentColor, COLOR),
          p_leader_telegram_id: tg, p_leader_name: text(b.leaderName, 40) || "Leader", p_note: text(b.note, 300) });
        invalidate(); return [200, { ok: true, id: guild }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/leader$/))) {
        const b = await body(req); const tg = Number(b.telegramId); const reason = text(b.reason, 300);
        if (!Number.isSafeInteger(tg) || tg <= 0 || reason.length < 3) fail(400, "invalid");
        await rpc("a782_admin_set_leader", { p_actor: null, p_guild: id(r[1]), p_telegram_id: tg, p_name: text(b.name, 40) || "Leader", p_reason: reason });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/status$/))) {
        const b = await body(req); const until = b.until ? new Date(b.until) : null;
        if (until && !(until > new Date())) fail(400, "invalid");
        await rpc("a782_set_guild_status", { p_actor: null, p_guild: id(r[1]), p_status: text(b.status, 20), p_reason: text(b.reason, 300), p_until: until ? until.toISOString() : null });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/alliance$/))) {
        const b = await body(req); if (typeof b.member !== "boolean") fail(400, "invalid");
        await rpc("a782_set_alliance", { p_actor: null, p_guild: id(r[1]), p_member: b.member, p_reason: text(b.reason, 300) });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "GET" && p === "/api/admin/guild-audit") {
        const g = url.searchParams.get("guild");
        let q = supabase.from("audit_log").select("id, action, actor_kind, entity_id, details, created_at").eq("entity_type", "guild").order("id", { ascending: false }).limit(200);
        if (g) q = q.eq("entity_id", id(g));
        const { data, error } = await q; if (error) fail(500, "generic"); return [200, { events: data || [] }];
      }
    }
    return null;
  }

  // true қайтарса, сұраныс өңделді
  async function handle(req, res, url, send) {
    if (!url.pathname.startsWith("/api/guilds") && !url.pathname.startsWith("/api/admin/guild")) return false;
    try {
      const out = await route(req, url);
      if (!out) return false;
      if (!res.destroyed) send(res, out[0], out[1]);
    } catch (e) {
      const status = e.status || 500;
      if (status === 500) log.error(e);
      if (!res.destroyed) { if (status === 413 || status === 408) res.setHeader("Connection", "close"); send(res, status, { error: status === 500 ? "generic" : e.code }); }
    }
    return true;
  }
  return { handle, drainMediaCleanup, _test: { publicPrefix, storageReady } };
}

module.exports = { createGuildApi };
