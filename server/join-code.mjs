import { randomInt } from "node:crypto";
import path from "node:path";

// Nine digits are easy to dictate but carry only about 30 bits. They are safe
// only together with the short lifetime and the shared limit on wrong guesses.
export const SIMPLE_JOIN_TTL_MS = 10 * 60_000;
const ATTEMPT_WINDOW_MS = 10 * 60_000;
const ATTEMPT_LIMIT = 20;
const SIMPLE_CODE = /^(\d{3})[ -]?(\d{3})[ -]?(\d{3})$/u;
const LONG_CODE = /^[A-Z0-9_-]{8}-[A-Z0-9_-]{8}$/u;

export function createSimpleCode() {
  return String(randomInt(1_000_000_000)).padStart(9, "0").replace(/(\d{3})(?=\d)/gu, "$1-");
}

export function parseJoinCode(input) {
  const value = String(input ?? "").trim().toUpperCase();
  const digits = SIMPLE_CODE.exec(value);
  if (digits) return { code: digits.slice(1).join("-"), simple: true };
  if (!LONG_CODE.test(value)) throw new Error("Invalid join code");
  return { code: value, simple: false };
}

async function withAttempts(root, action) {
  const { DatabaseSync } = await import("node:sqlite");
  // No await while the lock is held: another request may share this event loop.
  const db = new DatabaseSync(path.join(root, "join-attempts.db"));
  try {
    db.exec("PRAGMA busy_timeout = 5000; BEGIN IMMEDIATE");
    db.exec("CREATE TABLE IF NOT EXISTS attempt (id INTEGER PRIMARY KEY, at INTEGER NOT NULL)");
    const result = action(db);
    db.exec("COMMIT");
    return result;
  } finally {
    db.close();
  }
}

// Count the guess before looking at the code, so that parallel requests and
// several Gateway workers share one limit. A wrong guess names no session, so
// the limit is global to numeric codes. Long codes are never blocked by it.
export async function reserveAttempt(root) {
  return withAttempts(root, db => {
    const at = Date.now();
    db.prepare("DELETE FROM attempt WHERE at <= ?").run(at - ATTEMPT_WINDOW_MS);
    if (db.prepare("SELECT count(*) AS total FROM attempt").get().total >= ATTEMPT_LIMIT) {
      throw new Error("Too many join attempts");
    }
    return db.prepare("INSERT INTO attempt (at) VALUES (?)").run(at).lastInsertRowid;
  });
}

export async function releaseAttempt(root, id) {
  await withAttempts(root, db => { db.prepare("DELETE FROM attempt WHERE id = ?").run(id); });
}
