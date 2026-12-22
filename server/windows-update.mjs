import { linkSync, statSync } from "node:fs";
import { link, mkdir, readFile, readdir, stat, unlink, writeFile } from "node:fs/promises";
import { createHash, createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import path from "node:path";

const WINDOW_MS = 24 * 60 * 60_000;
const UPDATE_ID = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/iu;

function identity(updateId, revision) {
  if (typeof updateId !== "string" || !UPDATE_ID.test(updateId) ||
      !Number.isInteger(revision) || revision < 1 || revision > 2147483647) {
    throw new Error("Invalid Windows Update ID or revision");
  }
  return { updateId: updateId.toLowerCase(), revision };
}

export function approvedScope(scope) {
  if (scope === undefined) return undefined;
  if (!scope || Object.keys(scope).length !== 3 || !Number.isSafeInteger(scope.until) ||
      scope.until <= Date.now() || scope.until > Date.now() + WINDOW_MS) {
    throw new Error("Invalid Windows Update consent");
  }
  return { ...identity(scope.updateId, scope.revision), until: scope.until };
}

export function proposeUpdate(session, updateId, revision) {
  if (!session.client?.windowsUpdate) throw new Error("Client does not support Windows Update");
  const target = identity(updateId, revision);
  const scope = session.client.updateConsent;
  const createdAt = Date.now();
  if (scope && (scope.until <= createdAt || target.updateId !== scope.updateId || revision !== scope.revision)) {
    throw new Error("Invalid or expired Windows Update consent");
  }
  return {
    id: randomBytes(12).toString("hex"),
    kind: "windows-update",
    ...target,
    createdAt,
    expiresAt: scope?.until ?? createdAt + WINDOW_MS,
  };
}

// A single-use transition, shared by Gateway workers. Never recreate a closed session.
export async function markOnce(dir, name, data = "") {
  try {
    await writeFile(path.join(dir, name), data, { flag: "wx", mode: 0o600 });
    return true;
  } catch (error) {
    if (error.code === "EEXIST") return false;
    throw error;
  }
}

function matches(update, body) {
  return update && body?.commandId === update.id && body.updateId === update.updateId &&
    body.revision === update.revision;
}

export function validateStart(update, body) {
  if (!matches(update, body) || Object.keys(body).length !== 3) {
    throw new Error("Invalid Windows Update approval");
  }
}

export function validateOutcome(update, body, started) {
  const allowed = started
    ? ["verified", "reboot_required", "failed", "unverified", "not_ready"]
    : ["denied", "not_ready"];
  if (body?.commandId !== update.id || !allowed.includes(body.status) || Object.keys(body).length !== 2) {
    throw new Error("Invalid Windows Update outcome");
  }
}

const digest = value => createHash("sha256").update(value).digest();
const load = async file => JSON.parse(await readFile(file, "utf8"));

export async function prepareVerifier(dir, session, body) {
  const { update } = session;
  const late = Object.hasOwn(body ?? {}, "consentedAt");
  if (!matches(update, body) || Object.keys(body).length !== (late ? 5 : 4) ||
      (late && (session.client.updateConsent || !Number.isSafeInteger(body.consentedAt) ||
        body.consentedAt < update.createdAt || body.consentedAt > Date.now())) ||
      !Number.isSafeInteger(body.bootAt) || body.bootAt <= 0 || body.bootAt >= update.createdAt) {
    throw new Error("Invalid Windows Update preparation");
  }
  await stat(path.join(dir, "delivered"));
  const proof = "wu_" + randomBytes(32).toString("hex");
  // Only an interactive approval without startup consent can anchor a later
  // window. The single-use preparation freezes it before the task probe.
  const expiresAt = late ? body.consentedAt + WINDOW_MS : update.expiresAt;
  const verifier = { hash: digest(proof).toString("hex"), bootAt: body.bootAt, expiresAt };
  if (!await markOnce(dir, "verifier.json", JSON.stringify(verifier))) throw new Error("Preparation already used");
  return { commandId: update.id, expiresAt, proof };
}

function checkProof(update, verifier, proof, body) {
  if (!verifier || typeof proof !== "string" || !/^wu_[0-9a-f]{64}$/u.test(proof) ||
      !timingSafeEqual(digest(proof), Buffer.from(verifier.hash, "hex"))) throw new Error("Unauthorized");
  if (!matches(update, body) || Object.keys(body).length !== 6 ||
      !Number.isSafeInteger(body.bootAt) || update.expiresAt <= Date.now()) {
    throw new Error("Invalid or expired Windows Update report");
  }
}

// Only the restricted local verifier can acknowledge the probe. No polling
// or session credentials are available through this interface.
export async function acceptProbe(dir, update, proof, body) {
  const verifier = await load(path.join(dir, "verifier.json"));
  checkProof(update, verifier, proof, body);
  if (body.bootAt !== verifier.bootAt || body.status !== "ready") throw new Error("Invalid boot");
  if (!await markOnce(dir, "ready")) throw new Error("Probe already used");
}

// An immutable first receipt and at most one final post-restart outcome.
// Concurrent reports, revocation and retries must never overwrite a winner.
async function publish(dir, name, value, commit = link) {
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const temp = path.join(dir, randomBytes(12).toString("hex") + ".tmp");
  await writeFile(temp, JSON.stringify(value), { flag: "wx", mode: 0o600 });
  try {
    await commit(temp, path.join(dir, name));
    return true;
  } catch (error) {
    if (error.code !== "EEXIST") throw error;
    return false;
  } finally {
    await unlink(temp);
  }
}

// Bind one ACK to the original request without retaining a Relay credential.
// The tag lives inside the private verifier metadata, never in operator output.
function handoffTag(token, sessionId, commandId) {
  return createHmac("sha256", token).update(`reboot_required:${sessionId}:${commandId}`).digest();
}

export async function matchesHandoff(root, sessionId, token, body) {
  if (body?.status !== "reboot_required" || Object.keys(body).length !== 2 ||
      typeof token !== "string" || !token) return false;
  const receipt = await currentReceipt(root, sessionId);
  if (receipt?.status !== "reboot_required" || receipt.id !== body.commandId ||
      !receipt.verifier?.ack || receipt.expiresAt <= Date.now()) return false;
  return timingSafeEqual(Buffer.from(receipt.verifier.ack, "hex"), handoffTag(token, sessionId, receipt.id));
}

export async function recordUpdate(root, session, status, token) {
  const update = session.update;
  if (!update || update.expiresAt <= Date.now()) return;
  const receipt = { ...update, status, completedAt: Date.now() };
  if (status === "reboot_required") {
    receipt.verifier = await load(path.join(root, "sessions", session.id, "verifier.json"));
    receipt.verifier.ack = handoffTag(token, session.id, update.id).toString("hex");
  }
  return publish(path.join(root, "updates"), session.id + ".json", receipt);
}

async function currentReceipt(root, sessionId) {
  const dir = path.join(root, "updates");
  const initial = path.join(dir, sessionId + ".json");
  const final = path.join(dir, sessionId + ".final.json");
  try {
    const receipt = await load(initial);
    if (receipt.expiresAt <= Date.now()) {
      await Promise.all([initial, final, path.join(dir, sessionId + ".boots")].map(file => unlink(file).catch(error => {
        if (error.code !== "ENOENT") throw error;
      })));
      return null;
    }
    if (receipt.status === "reboot_required") {
      try { return await load(final); }
      catch (error) { if (error.code !== "ENOENT") throw error; }
    }
    return receipt;
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
    return null;
  }
}

export async function readReceipt(root, sessionId) {
  const receipt = await currentReceipt(root, sessionId);
  if (receipt) delete receipt.verifier;
  return receipt;
}

// Keep the boot decision and final publication in one critical section.
// Stage files before taking the lock. No await while another worker may be
// waiting for SQLite on the same event loop. Process death releases the lock.
async function transition(root, id, receipt, status, bootAt) {
  const { DatabaseSync } = await import("node:sqlite");
  const dir = path.join(root, "updates");
  const finalName = id + ".final.json";
  function commit(temp, final) {
    const db = new DatabaseSync(path.join(dir, id + ".boots"));
    try {
      db.exec("PRAGMA busy_timeout = 5000; BEGIN IMMEDIATE");
      // The initial receipt is immutable. Recheck its lifetime and terminal
      // state under the lock, including any intervening operator revocation.
      statSync(path.join(dir, id + ".json"));
      if (receipt.expiresAt <= Date.now() ||
          statSync(path.join(dir, finalName), { throwIfNoEntry: false })) throw new Error("Unauthorized");
      if (status !== "interrupted") {
        db.exec("CREATE TABLE IF NOT EXISTS observation (id INTEGER PRIMARY KEY, seen INTEGER NOT NULL)");
        const last = db.prepare("SELECT seen FROM observation WHERE id = 1").get();
        if (last && last.seen >= bootAt) throw new Error("Boot already observed");
      }
      if (status === "restart_pending") {
        db.prepare("INSERT OR REPLACE INTO observation VALUES (1, ?)").run(Date.now());
      } else if (status !== "restart_notice") {
        linkSync(temp, final);
      }
      db.exec("COMMIT");
    } finally {
      db.close();
    }
  }

  // A notice checks for revocation and duplicates before warning users.
  // It never consumes a boot or acknowledges a restart request.
  if (status === "restart_pending" || status === "restart_notice") {
    commit();
    return;
  }
  delete receipt.verifier;
  const value = { ...receipt, status, bootAt, completedAt: Date.now() };
  if (!await publish(dir, finalName, value, commit)) throw new Error("Expired or already used");
}

export async function acceptReport(root, proof, body) {
  const receipt = await currentReceipt(root, body.sessionId);
  if (receipt?.status !== "reboot_required") throw new Error("Unauthorized");
  checkProof(receipt, receipt.verifier, proof, body);
  if (!["verified", "unverified", "restart_pending", "restart_notice"].includes(body.status) ||
      body.bootAt <= receipt.verifier.bootAt ||
      body.bootAt <= receipt.completedAt || body.bootAt > Date.now()) throw new Error("Invalid restart report");
  await transition(root, body.sessionId, receipt, body.status, body.bootAt);
}

export async function revokeVerifier(root, sessionId) {
  const receipt = await currentReceipt(root, sessionId);
  if (receipt?.status !== "reboot_required") return false;
  await transition(root, sessionId, receipt, "interrupted");
  return true;
}

export async function pruneReceipts(root) {
  const dir = path.join(root, "updates");
  await mkdir(dir, { recursive: true, mode: 0o700 });
  for (const name of await readdir(dir)) {
    if (/^[a-f0-9]{24}\.json$/u.test(name)) await readReceipt(root, name.slice(0, -5));
  }
}
