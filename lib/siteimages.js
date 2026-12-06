"use strict";
// Сайт суреттері Supabase Storage-те (site-media). Дерекқорда тек ашық сілтеме сақталады — data:image жоқ.
// Жол мазмұннан (SHA-256) шығады: сол сурет қайта жүктелсе, жаңа файл құрылмайды (идемпотентті).
const crypto = require("crypto");
const { validateImage } = require("./images");

const BUCKET = "site-media";
const DATA_RE = /^data:image\/(png|jpe?g|webp);base64,([A-Za-z0-9+/]+={0,2})$/;
const isDataImage = v => typeof v === "string" && v.startsWith("data:image/");

function decodeDataImage(value) {
  const m = DATA_RE.exec(String(value || ""));
  if (!m) return { ok: false, code: "bad_image" };
  const buf = Buffer.from(m[2], "base64");
  const v = validateImage(buf, "site");
  if (!v.ok) return { ok: false, code: "bad_image_" + v.code };
  return { ok: true, buf, info: v.info };
}

function folderSafe(folder) {
  const f = String(folder || "misc");
  if (!/^[a-z]+(\/[A-Za-z0-9_-]{1,64})?$/.test(f)) throw Object.assign(new Error("bad_folder"), { status: 400, code: "bad_folder" });
  return f;
}

function planImage(value, folder) {
  const d = decodeDataImage(value);
  if (!d.ok) return d;
  const sha = crypto.createHash("sha256").update(d.buf).digest("hex");
  return { ok: true, buf: d.buf, mime: d.info.mime, sha, path: `${folderSafe(folder)}/${sha.slice(0, 40)}.${d.info.ext}` };
}

const publicUrl = (origin, objectPath) => `${String(origin).replace(/\/+$/, "")}/storage/v1/object/public/${BUCKET}/${objectPath}`;

async function withTimeout(promise, ms) {
  let t;
  try { return await Promise.race([promise, new Promise((_, rej) => { t = setTimeout(() => rej(new Error("timeout")), ms); })]); }
  finally { clearTimeout(t); }
}

// Жүктеу: бар болса (сол мазмұн, сол жол) — қате емес
async function upload(supabase, plan, timeoutMs = 15000) {
  let res;
  try { res = await withTimeout(supabase.storage.from(BUCKET).upload(plan.path, plan.buf, { contentType: plan.mime, upsert: false }), timeoutMs); }
  catch (error) { res = { error: { message: String(error?.message || error) } }; }
  if (!res.error) return true;
  const m = String(res.error.message || "") + " " + String(res.error.statusCode || res.error.status || "");
  // Жол = мазмұн SHA-256: «бар» деген хабар ғана сол мазмұн бар дегенді білдіреді (жалаң 409 емес)
  if (/already exists|duplicate/i.test(m)) return true;
  throw Object.assign(new Error("image_upload_failed"), { status: 503, code: "image_upload_failed" });
}

// Сервер: data:image → Storage сілтемесі; https сілтеме өзгеріссіз; басқасы → ""
async function storeImage({ supabase, origin, value, folder, maxChars = 70000 }) {
  const s = String(value ?? "").trim().slice(0, maxChars);
  if (/^https:\/\/\S+$/.test(s)) return s;
  if (!isDataImage(s)) return "";
  const plan = planImage(s, folder);
  if (!plan.ok) throw Object.assign(new Error(plan.code), { status: 400, code: "bad_image" });
  await upload(supabase, plan);
  return publicUrl(origin, plan.path);
}

module.exports = { BUCKET, isDataImage, decodeDataImage, planImage, publicUrl, upload, storeImage };
