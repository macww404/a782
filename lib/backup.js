// A782 сақтық көшірмесі: AES-256-GCM, кілт құпия сөзден scrypt арқылы алынады.
// Құпия сөз серверде де, файлда да сақталмайды. Кіру сессиялары көшірмеге кірмейді.
"use strict";
const crypto = require("crypto");

const FORMAT = "a782-backup";
const VERSION = 1;
const MIN_PASSPHRASE = 12;
const KDF = { N: 2 ** 15, r: 8, p: 1, maxmem: 64 * 1024 * 1024 };

function checkPassphrase(passphrase) {
  if (typeof passphrase !== "string" || passphrase.length < MIN_PASSPHRASE || passphrase.length > 200) {
    throw Object.assign(new Error("weak_passphrase"), { code: "weak_passphrase", status: 400 });
  }
}

const deriveKey = (passphrase, salt, kdf = KDF) =>
  crypto.scryptSync(passphrase, salt, 32, { N: kdf.N, r: kdf.r, p: kdf.p, maxmem: KDF.maxmem });

// Сайт деректерінің негізгі құрылымын тексеру (сервер жүктегендегі тексерумен бірдей)
function validateData(data) {
  if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("invalid_backup_data");
  if (!data.owner || typeof data.owner !== "object") throw new Error("invalid_backup_data: owner");
  if (!Array.isArray(data.users)) throw new Error("invalid_backup_data: users");
  return data;
}

function summarize(data) {
  const count = value => Array.isArray(value) ? value.length : 0;
  return {
    users: count(data.users), orders: count(data.orders), games: count(data.games),
    giveaways: count(data.giveaways), products: count(data.products), modpacks: count(data.modpacks)
  };
}

function createBackup(data, passphrase, now = new Date()) {
  checkPassphrase(passphrase);
  const snapshot = structuredClone(data);
  validateData(snapshot);
  snapshot.sessions = {};
  const salt = crypto.randomBytes(16), iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", deriveKey(passphrase, salt), iv);
  cipher.setAAD(Buffer.from(`${FORMAT}:${VERSION}`));
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(snapshot), "utf8"), cipher.final()]);
  return {
    format: FORMAT, version: VERSION, createdAt: now.toISOString(),
    kdf: { name: "scrypt", N: KDF.N, r: KDF.r, p: KDF.p, salt: salt.toString("base64") },
    cipher: "aes-256-gcm", iv: iv.toString("base64"),
    tag: cipher.getAuthTag().toString("base64"), data: encrypted.toString("base64")
  };
}

function openBackup(file, passphrase) {
  if (!file || file.format !== FORMAT || file.version !== VERSION || file.cipher !== "aes-256-gcm" ||
      file.kdf?.name !== "scrypt") throw new Error("unknown_backup_format");
  const kdf = { N: Number(file.kdf.N), r: Number(file.kdf.r), p: Number(file.kdf.p) };
  if (!(kdf.N >= 2 ** 14 && kdf.N <= 2 ** 20 && kdf.r >= 1 && kdf.r <= 16 && kdf.p >= 1 && kdf.p <= 4)) {
    throw new Error("unknown_backup_format");
  }
  const key = deriveKey(String(passphrase), Buffer.from(file.kdf.salt, "base64"), kdf);
  const decipher = crypto.createDecipheriv("aes-256-gcm", key, Buffer.from(file.iv, "base64"));
  decipher.setAAD(Buffer.from(`${FORMAT}:${VERSION}`));
  decipher.setAuthTag(Buffer.from(file.tag, "base64"));
  let plain;
  try {
    plain = Buffer.concat([decipher.update(Buffer.from(file.data, "base64")), decipher.final()]);
  } catch {
    throw new Error("wrong_passphrase_or_damaged_file");
  }
  return validateData(JSON.parse(plain.toString("utf8")));
}

module.exports = { createBackup, openBackup, validateData, summarize, checkPassphrase, MIN_PASSPHRASE };
