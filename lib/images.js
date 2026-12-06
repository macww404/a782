"use strict";
// Суретті тәуелділіксіз тексеру: форматты нақты байттан (magic bytes), өлшемді файл тақырыбынан анықтайды.
// Кеңейтімге де, клиент жіберген Content-Type-қа да сенбейді.

const RULES = {
  logo:   { maxBytes: 5 * 1024 * 1024,  minW: 128, minH: 128, maxW: 2048, maxH: 2048, minRatio: 0.8, maxRatio: 1.25 },
  // Матч дәлелінің скриншоты: 10 МБ (guild-media bucket шегі), кез келген бағдар (телефон/компьютер)
  proof:  { maxBytes: 10 * 1024 * 1024, minW: 200, minH: 200, maxW: 8192, maxH: 8192, minRatio: 0.1, maxRatio: 10 },
  banner: { maxBytes: 10 * 1024 * 1024, minW: 960, minH: 240, maxW: 3840, maxH: 1600, minRatio: 2.2, maxRatio: 4.2 },
  // Сайт суреттері (аватар, профиль баннері, өнім): бұрынғы шек сақталады (base64 70 000 таңба ≈ 52 КБ), өлшемге жұмсақ
  site:   { maxBytes: 64 * 1024,       minW: 8,   minH: 8,   maxW: 4096, maxH: 4096, minRatio: 0.05, maxRatio: 20 }
};

function pngInfo(b) {
  if (b.length < 33 || b.readUInt32BE(0) !== 0x89504e47 || b.readUInt32BE(4) !== 0x0d0a1a0a) return null;
  if (b.toString("ascii", 12, 16) !== "IHDR") return null;
  // Соңы IEND болуы керек (жартылай/бүлінген файлды тоқтатады)
  if (b.toString("ascii", b.length - 8, b.length - 4) !== "IEND") return null;
  return { type: "png", mime: "image/png", ext: "png", width: b.readUInt32BE(16), height: b.readUInt32BE(20) };
}

function jpegInfo(b) {
  if (b.length < 4 || b[0] !== 0xff || b[1] !== 0xd8) return null;
  // EOI маркері соңғы 1 КБ ішінде болуы керек (кейбір телефондар соңына аз ғана қосымша байт жазады)
  const eoi = b.lastIndexOf(Buffer.from([0xff, 0xd9]));
  if (eoi < 2 || eoi < b.length - 1024) return null;
  let i = 2;
  while (i + 9 < b.length) {
    if (b[i] !== 0xff) return null;
    const marker = b[i + 1];
    if (marker === 0xd8 || (marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) { i += 2; continue; }
    const len = b.readUInt16BE(i + 2);
    if (len < 2) return null;
    // SOF0..SOF15 (DHT, JPG, DAC-тан басқасы)
    if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) {
      return { type: "jpeg", mime: "image/jpeg", ext: "jpg", height: b.readUInt16BE(i + 5), width: b.readUInt16BE(i + 7) };
    }
    i += 2 + len;
  }
  return null;
}

function webpInfo(b) {
  if (b.length < 30 || b.toString("ascii", 0, 4) !== "RIFF" || b.toString("ascii", 8, 12) !== "WEBP") return null;
  if (b.readUInt32LE(4) + 8 !== b.length) return null;
  const chunk = b.toString("ascii", 12, 16);
  let width, height;
  if (chunk === "VP8 ") {
    if (b[23] !== 0x9d || b[24] !== 0x01 || b[25] !== 0x2a) return null;
    width = b.readUInt16LE(26) & 0x3fff; height = b.readUInt16LE(28) & 0x3fff;
  } else if (chunk === "VP8L") {
    if (b[20] !== 0x2f) return null;
    const v = b.readUInt32LE(21);
    width = (v & 0x3fff) + 1; height = ((v >> 14) & 0x3fff) + 1;
  } else if (chunk === "VP8X") {
    width = 1 + b.readUIntLE(24, 3); height = 1 + b.readUIntLE(27, 3);
  } else return null;
  return { type: "webp", mime: "image/webp", ext: "webp", width, height };
}

// Қайтарады: { ok: true, info } немесе { ok: false, code }
function validateImage(buf, kind) {
  const rule = RULES[kind];
  if (!rule) return { ok: false, code: "bad_kind" };
  if (!Buffer.isBuffer(buf) || !buf.length) return { ok: false, code: "empty" };
  if (buf.length > rule.maxBytes) return { ok: false, code: "too_large" };
  const info = pngInfo(buf) || jpegInfo(buf) || webpInfo(buf);
  if (!info) return { ok: false, code: "bad_format" };
  const { width: w, height: h } = info;
  if (!(w > 0 && h > 0)) return { ok: false, code: "bad_format" };
  if (w < rule.minW || h < rule.minH) return { ok: false, code: "too_small" };
  if (w > rule.maxW || h > rule.maxH) return { ok: false, code: "too_big_dimensions" };
  const ratio = w / h;
  if (ratio < rule.minRatio || ratio > rule.maxRatio) return { ok: false, code: "bad_ratio" };
  return { ok: true, info };
}

module.exports = { validateImage, RULES };
