import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { chmod, mkdir, readFile, readdir, rename, rm, stat, unlink, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import {
  SIMPLE_JOIN_TTL_MS, createSimpleCode, parseJoinCode, releaseAttempt, reserveAttempt,
} from "./join-code.mjs";
import {
  acceptProbe, acceptReport, approvedScope, markOnce, matchesHandoff, prepareVerifier, proposeUpdate, pruneReceipts,
  readReceipt, recordUpdate, revokeVerifier, validateOutcome, validateStart,
} from "./windows-update.mjs";

const SESSION_ID_PATTERN = /^[a-f0-9]{24}$/u;
const COMMAND_ID_PATTERN = /^[a-f0-9]{24}$/u;
const COMMAND_TEMP_PATTERN = /^[a-f0-9]{24}\.json\.\d+\.[a-f0-9]{24}\.tmp$/u;
const DEFAULT_JOIN_TTL_MS = 30 * 60_000;

function now() {
  return Date.now();
}

function randomId() {
  return randomBytes(12).toString("hex");
}

function randomToken(bytes = 32) {
  return randomBytes(bytes).toString("base64url");
}

function hash(value) {
  return createHash("sha256").update(value, "utf8").digest("hex");
}

function safeEqualHex(left, right) {
  if (typeof left !== "string" || typeof right !== "string") return false;
  const a = Buffer.from(left, "hex");
  const b = Buffer.from(right, "hex");
  return a.length === b.length && timingSafeEqual(a, b);
}

function assertId(value, pattern, label) {
  if (typeof value !== "string" || !pattern.test(value)) throw new Error(`Invalid ${label}`);
}

async function atomicJson(file, value, mode = 0o600) {
  // Parents are created during session setup. Never recreate a revoked session.
  const temporary = `${file}.${process.pid}.${randomId()}.tmp`;
  await writeFile(temporary, `${JSON.stringify(value)}\n`, { mode, flag: "wx" });
  await rename(temporary, file);
  await chmod(file, mode).catch(() => {});
}

async function readJson(file) {
  return JSON.parse(await readFile(file, "utf8"));
}

export function resolveStateRoot() {
  return path.resolve(
    process.env.OPENCLAW_POWERSHELL_RELAY_DIR ??
      path.join(process.env.OPENCLAW_STATE_DIR ?? path.join(homedir(), ".openclaw"), "powershell-relay"),
  );
}

export class RelayStore {
  constructor(root = resolveStateRoot()) {
    this.root = path.resolve(root);
  }

  async init() {
    await mkdir(path.join(this.root, "sessions"), { recursive: true, mode: 0o700 });
    await mkdir(path.join(this.root, "join"), { recursive: true, mode: 0o700 });
    await chmod(this.root, 0o700).catch(() => {});
  }

  async pruneExpired() {
    await this.init();
    await pruneReceipts(this.root);
    const sessionsRoot = path.join(this.root, "sessions");
    for (const name of await readdir(sessionsRoot)) {
      if (!SESSION_ID_PATTERN.test(name)) continue;
      try {
        const session = await this.readSession(name);
        const deadline = session.maintenance ? session.update.expiresAt : session.expiresAt;
        const sessionExpired = deadline !== null && deadline <= now();
        const abandonedJoinExpired = !session.enrolledAt && session.joinExpiresAt <= now();
        if (sessionExpired || abandonedJoinExpired || session.revokedAt ||
            (session.update && await readReceipt(this.root, name))) await this.destroySession(session);
      } catch (error) {
        if (error?.code !== "ENOENT") throw error;
      }
    }
  }

  sessionDir(sessionId) {
    assertId(sessionId, SESSION_ID_PATTERN, "session ID");
    return path.join(this.root, "sessions", sessionId);
  }

  async readSession(sessionId) {
    const dir = this.sessionDir(sessionId);
    const session = await readJson(path.join(dir, "session.json"));
    if (session.update && (await readdir(dir)).includes("approved")) {
      const verifier = await readJson(path.join(dir, "verifier.json"));
      session.update.expiresAt = verifier.expiresAt ?? session.update.expiresAt;
      session.maintenance = true;
    }
    return session;
  }

  async writeSession(session) {
    await atomicJson(path.join(this.sessionDir(session.id), "session.json"), session);
  }

  assertActive(session, deadline = session.expiresAt) {
    if (session.revokedAt) throw new Error("Session revoked");
    if (deadline !== null && deadline <= now()) throw new Error("Session expired");
  }

  async createSession({
    ttlMs = 30 * 60_000,
    simpleCode = false,
    joinTtlMs = simpleCode ? SIMPLE_JOIN_TTL_MS : DEFAULT_JOIN_TTL_MS,
    commandTimeoutSeconds = 120,
    requiresApproval = true,
  } = {}) {
    await this.init();
    if (ttlMs !== null && (!Number.isInteger(ttlMs) || ttlMs < 60_000 || ttlMs > 8 * 60 * 60_000)) {
      throw new Error("TTL must be between 1 minute and 8 hours");
    }
    if (!Number.isInteger(joinTtlMs) || joinTtlMs < 60_000 || joinTtlMs > 60 * 60_000) {
      throw new Error("Join TTL must be between 1 and 60 minutes");
    }
    if (simpleCode && joinTtlMs > SIMPLE_JOIN_TTL_MS) {
      throw new Error("Numeric join codes are limited to 10 minutes");
    }
    if (!Number.isInteger(commandTimeoutSeconds) || commandTimeoutSeconds < 5 || commandTimeoutSeconds > 900) {
      throw new Error("Command timeout must be between 5 and 900 seconds");
    }
    const id = randomId();
    await this.pruneExpired();
    const joinCode = simpleCode
      ? await this.unusedSimpleCode()
      : `${randomToken(8).slice(0, 8)}-${randomToken(8).slice(0, 8)}`.toUpperCase();
    const createdAt = now();
    const expiresAt = ttlMs === null ? null : createdAt + ttlMs;
    const joinExpiresAt = Math.min(createdAt + joinTtlMs, expiresAt ?? Number.POSITIVE_INFINITY);
    const session = {
      id,
      createdAt,
      expiresAt,
      joinExpiresAt,
      commandTimeoutSeconds,
      requiresApproval: requiresApproval !== false,
      joinCodeHash: hash(joinCode),
      clientTokenHash: null,
      enrolledAt: null,
      revokedAt: null,
      closedAt: null,
      client: null,
    };
    const dir = this.sessionDir(id);
    await mkdir(path.join(dir, "commands"), { recursive: true, mode: 0o700 });
    await mkdir(path.join(dir, "results"), { recursive: true, mode: 0o700 });
    await this.writeSession(session);
    await atomicJson(path.join(this.root, "join", `${session.joinCodeHash}.json`), { sessionId: id, expiresAt: session.joinExpiresAt });
    return { session, joinCode };
  }

  async unusedSimpleCode() {
    const pending = await readdir(path.join(this.root, "join"));
    let code;
    do code = createSimpleCode(); while (pending.includes(`${hash(code)}.json`));
    return code;
  }

  async enroll(joinCode, client = {}) {
    const { code, simple } = parseJoinCode(joinCode);
    if (!simple) return this.#consumeCode(code, client);
    await this.init();
    const attempt = await reserveAttempt(this.root);
    const enrollment = await this.#consumeCode(code, client);
    // The code is already consumed. A failed cleanup must not lose the session.
    await releaseAttempt(this.root, attempt).catch(() => {});
    return enrollment;
  }

  async #consumeCode(code, client) {
    const codeHash = hash(code);
    const lookupPath = path.join(this.root, "join", `${codeHash}.json`);
    const consumedPath = `${lookupPath}.used-${randomId()}`;
    try {
      await rename(lookupPath, consumedPath);
    } catch (error) {
      if (error?.code === "ENOENT") throw new Error("Join code is invalid, expired, or already used");
      throw error;
    }
    try {
      const lookup = await readJson(consumedPath);
      const session = await this.readSession(lookup.sessionId);
      if (lookup.expiresAt <= now()) {
        await this.destroySession(session);
        throw new Error("Join code is invalid, expired, or already used");
      }
      this.assertActive(session);
      if (!safeEqualHex(session.joinCodeHash, codeHash) || session.enrolledAt) {
        throw new Error("Join code is invalid, expired, or already used");
      }
      const clientToken = randomToken();
      session.clientTokenHash = hash(clientToken);
      session.enrolledAt = now();
      session.client = {
        computerName: String(client.computerName ?? "").slice(0, 128),
        userName: String(client.userName ?? "").slice(0, 128),
        isAdmin: client.isAdmin === true,
        psVersion: String(client.psVersion ?? "").slice(0, 64),
        windowsUpdate: client.windowsUpdate === true,
        updateConsent: approvedScope(client.updateConsent),
      };
      await this.writeSession(session);
      return { session, clientToken };
    } finally {
      await unlink(consumedPath).catch(() => {});
    }
  }

  async authenticate(sessionId, token) {
    const session = await this.readSession(sessionId);
    this.assertActive(session);
    return this.#checkToken(session, token);
  }

  async #checkToken(session, token) {
    if (!session.clientTokenHash || !safeEqualHex(session.clientTokenHash, hash(String(token ?? "")))) {
      throw new Error("Unauthorized session token");
    }
    if (session.update && await readReceipt(this.root, session.id)) throw new Error("Session revoked");
    return session;
  }

  // Keep the lock file stable for the lifetime of the session. SQLite's
  // exclusive transaction holds an OS lock, released even on process death.
  // Never unlink the file to unlock it: another writer could hold it already.
  async withQueue(sessionId, enqueue) {
    const dir = this.sessionDir(sessionId);
    const { DatabaseSync } = await import("node:sqlite");
    const lock = new DatabaseSync(path.join(dir, "enqueue.lock"));
    try {
      try {
        lock.exec("BEGIN EXCLUSIVE");
      } catch (error) {
        if (error.errcode === 5) throw new Error("Queue busy", { cause: error }); // SQLITE_BUSY
        throw error;
      }
      const session = await this.readSession(sessionId);
      this.assertActive(session);
      if (!session.enrolledAt) throw new Error("Client is not connected");
      if (session.update) throw new Error("Session reserved for Windows Update");
      return await enqueue(session, path.join(dir, "commands"));
    } finally {
      lock.close();
    }
  }

  async enqueueWindowsUpdate(sessionId, updateId, revision) {
    return this.withQueue(sessionId, async (session, directory) => {
      // Under the exclusive lock, atomicJson staging files can only be
      // abandoned writes. All other entries still block update admission.
      if ((await readdir(directory)).some(name => !COMMAND_TEMP_PATTERN.test(name))) {
        throw new Error("Windows Update requires an empty queue");
      }
      session.update = proposeUpdate(session, updateId, revision);
      session.expiresAt = Math.min(session.expiresAt ?? Infinity, session.update.expiresAt);
      await this.writeSession(session);
      return session.update;
    });
  }

  async prepareWindowsUpdate(sessionId, token, body) {
    const session = await this.authenticate(sessionId, token);
    return prepareVerifier(this.sessionDir(sessionId), session, body);
  }

  async reportWindowsUpdate(proof, body) {
    const dir = this.sessionDir(body?.sessionId);
    if (body.status === "ready") {
      const session = await this.readSession(body.sessionId);
      this.assertActive(session);
      return acceptProbe(dir, session.update, proof, body);
    }
    return acceptReport(this.root, proof, body);
  }

  async startWindowsUpdate(sessionId, token, body) {
    const session = await this.authenticate(sessionId, token);
    validateStart(session.update, body);
    const dir = this.sessionDir(sessionId);
    await stat(path.join(dir, "delivered"));
    if (!(await readdir(dir)).includes("ready")) throw new Error("Missing verifier readiness");
    if (!await markOnce(dir, "approved")) throw new Error("Approval already used");
    const approved = await this.authenticate(sessionId, token);
    return { commandId: approved.update.id, expiresAt: approved.update.expiresAt };
  }

  async windowsUpdateStatus(sessionId) {
    assertId(sessionId, SESSION_ID_PATTERN, "session ID");
    const receipt = await readReceipt(this.root, sessionId);
    if (receipt) return receipt;
    const session = await this.readSession(sessionId);
    this.assertActive(session, session.maintenance ? session.update.expiresAt : session.expiresAt);
    if (!session.update) throw new Error("No Windows Update requested");
    return { ...session.update, status: session.maintenance ? "maintenance" : "pending" };
  }

  async enqueueCommand(sessionId, script, timeoutSeconds) {
    if (typeof script !== "string" || !script.trim() || Buffer.byteLength(script, "utf8") > 256 * 1024) {
      throw new Error("Command must contain 1 to 262144 UTF-8 bytes");
    }
    return this.withQueue(sessionId, async (session, directory) => {
      const effectiveTimeout = timeoutSeconds ?? session.commandTimeoutSeconds;
      if (!Number.isInteger(effectiveTimeout) || effectiveTimeout < 5 || effectiveTimeout > 900) {
        throw new Error("Command timeout must be between 5 and 900 seconds");
      }
      const command = { id: randomId(), createdAt: now(), timeoutSeconds: effectiveTimeout, script };
      await atomicJson(path.join(directory, `${command.id}.json`), command);
      return command;
    });
  }

  async nextCommand(sessionId, token) {
    const session = await this.authenticate(sessionId, token);
    if (session.update) {
      // Offering the proposal does not mean the GET response arrived. Only
      // /start consumes the single-use approval after the verifier probe.
      const dir = this.sessionDir(sessionId);
      await markOnce(dir, "delivered");
      return (await readdir(dir)).includes("approved") ? null : session.update;
    }
    const directory = path.join(this.sessionDir(sessionId), "commands");
    const names = (await readdir(directory)).filter((name) => COMMAND_ID_PATTERN.test(name.replace(/\.json$/u, ""))).sort();
    if (!names.length) return null;
    return readJson(path.join(directory, names[0]));
  }

  async saveResult(sessionId, token, result) {
    assertId(sessionId, SESSION_ID_PATTERN, "session ID");
    try {
      await this.saveActiveResult(sessionId, token, result);
    } catch (error) {
      // The first POST may have closed the session before its ACK arrived.
      // Only acknowledge the exact pending handoff. Never reopen the session.
      if (!await matchesHandoff(this.root, sessionId, token, result)) throw error;
    }
  }

  async saveActiveResult(sessionId, token, result) {
    const session = await this.readSession(sessionId);
    // Only the foreground outcome of an already started installation can
    // cross the access deadline. No other endpoint uses this exception.
    const outcome = session.maintenance && result?.commandId === session.update.id;
    this.assertActive(session, outcome ? session.update.expiresAt : session.expiresAt);
    await this.#checkToken(session, token);
    if (session.update) {
      // The script left the queue before its ACK reached the foreground client.
      // A retry can only acknowledge that exact stored result, never consume the update.
      if (result?.commandId !== session.update.id) {
        const saved = await this.readResult(sessionId, result?.commandId);
        if (saved && result.status === saved.status && (result.output ?? "") === saved.output &&
            Object.keys(result).every(key => ["commandId", "status", "output"].includes(key))) return;
        throw new Error("Invalid previous command result");
      }
      const names = await readdir(this.sessionDir(sessionId));
      if (!names.includes("delivered")) throw new Error("Invalid Windows Update delivery");
      validateOutcome(session.update, result, session.maintenance);
      // A transient write error must leave the original handoff retryable.
      if (!await recordUpdate(this.root, session, result.status, token)) throw new Error("Invalid or expired result");
      await this.removeSessionFiles(session);
      return;
    }
    const commandId = String(result?.commandId ?? "");
    assertId(commandId, COMMAND_ID_PATTERN, "command ID");
    const status = String(result?.status ?? "");
    if (!["ok", "error", "timeout", "denied"].includes(status)) throw new Error("Invalid result status");
    const output = String(result?.output ?? "");
    if (Buffer.byteLength(output, "utf8") > 1024 * 1024) throw new Error("Result exceeds 1 MiB");
    const resultPath = path.join(this.sessionDir(sessionId), "results", `${commandId}.json`);
    try {
      await stat(resultPath);
      return;
    } catch (error) {
      if (error?.code !== "ENOENT") throw error;
    }
    const commandPath = path.join(this.sessionDir(sessionId), "commands", `${commandId}.json`);
    await stat(commandPath);
    await atomicJson(resultPath, {
      commandId,
      status,
      output,
      completedAt: now(),
    });
    await unlink(commandPath).catch(() => {});
  }

  async readResult(sessionId, commandId) {
    assertId(commandId, COMMAND_ID_PATTERN, "command ID");
    try {
      return await readJson(path.join(this.sessionDir(sessionId), "results", `${commandId}.json`));
    } catch (error) {
      if (error?.code === "ENOENT") return null;
      throw error;
    }
  }

  async close(sessionId, token) {
    const session = await this.authenticate(sessionId, token);
    session.closedAt = now();
    session.revokedAt = session.closedAt;
    await this.destroySession(session);
  }

  async revoke(sessionId) {
    let session;
    try { session = await this.readSession(sessionId); }
    catch (error) {
      if (error.code !== "ENOENT" || !await revokeVerifier(this.root, sessionId)) throw error;
      return { id: sessionId, revokedAt: now() };
    }
    session.revokedAt = session.revokedAt ?? now();
    const recorded = await this.destroySession(session);
    // A concurrent reboot handoff can win the initial receipt race while
    // revoke still holds a reference to the original session.
    if (session.update && !recorded) await revokeVerifier(this.root, sessionId);
    return session;
  }

  async destroySession(session) {
    try {
      if (session.update) return await recordUpdate(this.root, session, "interrupted");
    } finally {
      // Receipt storage failure must never prevent revocation.
      await this.removeSessionFiles(session);
    }
  }

  async removeSessionFiles(session) {
    const lookupPath = path.join(this.root, "join", `${session.joinCodeHash}.json`);
    await unlink(lookupPath).catch(() => {});
    await rm(this.sessionDir(session.id), { recursive: true, force: true });
  }
}
