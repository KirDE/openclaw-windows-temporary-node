#!/usr/bin/env node
import { readFile } from "node:fs/promises";
import { connectCommand, parseRelayUrl } from "./server/join-code.mjs";
import { RelayStore } from "./server/state.mjs";

function usage() {
  console.error(`Usage:
  node operator.mjs create [--ttl-minutes 30 | --no-expiry] [--no-confirmation] [--simple-code | --relay-url <https-url>] [--timeout-seconds 120]
  node operator.mjs status --session <id>
  node operator.mjs windows-update --session <id> --update-id <guid> --revision <number>
  node operator.mjs windows-update-status --session <id>
  node operator.mjs exec --session <id> --command-file <path> [--timeout-seconds 120] [--wait-seconds 180]
  node operator.mjs revoke --session <id>`);
}

function parseArgs(argv) {
  const [action, ...rest] = argv;
  const options = Object.create(null);
  for (let index = 0; index < rest.length;) {
    const key = rest[index];
    if (!key?.startsWith("--")) throw new Error("Invalid arguments");
    if (Object.hasOwn(options, key.slice(2))) throw new Error("Duplicate option");
    const value = rest[index + 1];
    if (value === undefined || value.startsWith("--")) {
      options[key.slice(2)] = true;
      index += 1;
    } else {
      options[key.slice(2)] = value;
      index += 2;
    }
  }
  return { action, options };
}

function integer(value, fallback) {
  if (value === undefined) return fallback;
  const parsed = Number(value);
  if (!Number.isInteger(parsed)) throw new Error(`Expected integer, got ${value}`);
  return parsed;
}

async function sleep(milliseconds) {
  await new Promise((resolve) => setTimeout(resolve, milliseconds));
}

const store = new RelayStore();
try {
  const { action, options } = parseArgs(process.argv.slice(2));
  if (action === "create") {
    if (options["no-expiry"] && options["ttl-minutes"] !== undefined) {
      throw new Error("--no-expiry and --ttl-minutes cannot be combined");
    }
    if (options["simple-code"] !== undefined && options["simple-code"] !== true) {
      throw new Error("--simple-code takes no value");
    }
    const relayUrl = options["relay-url"] === undefined ? undefined : parseRelayUrl(options["relay-url"]);
    if (relayUrl && options["simple-code"]) {
      throw new Error("--relay-url uses a long code and cannot be combined with --simple-code");
    }
    const ttlMinutes = options["no-expiry"] ? null : integer(options["ttl-minutes"], 30);
    const commandTimeoutSeconds = integer(options["timeout-seconds"], 120);
    const { session, joinCode } = await store.createSession({
      ttlMs: ttlMinutes === null ? null : ttlMinutes * 60_000,
      commandTimeoutSeconds,
      requiresApproval: !options["no-confirmation"],
      simpleCode: options["simple-code"] === true,
    });
    console.log(JSON.stringify({
      sessionId: session.id,
      joinCode,
      expiresAt: session.expiresAt === null ? null : new Date(session.expiresAt).toISOString(),
      joinCodeExpiresAt: new Date(session.joinExpiresAt).toISOString(),
      requiresApproval: session.requiresApproval,
      connectCommand: relayUrl && connectCommand(relayUrl, joinCode),
    }));
  } else if (action === "status") {
    if (!options.session) throw new Error("--session is required");
    const session = await store.readSession(options.session);
    const update = session.update && await store.windowsUpdateStatus(session.id);
    console.log(JSON.stringify({
      sessionId: session.id,
      mode: update?.status === "maintenance" ? "maintenance" : "temporary",
      windowsUpdate: update,
      createdAt: new Date(session.createdAt).toISOString(),
      expiresAt: session.expiresAt === null ? null : new Date(session.expiresAt).toISOString(),
      requiresApproval: session.requiresApproval !== false,
      enrolled: Boolean(session.enrolledAt),
      revoked: Boolean(session.revokedAt),
      closed: Boolean(session.closedAt),
      client: session.client,
    }));
  } else if (action === "windows-update" || action === "windows-update-status") {
    const request = action === "windows-update";
    const keys = request ? ["session", "update-id", "revision"] : ["session"];
    if (Object.keys(options).length !== keys.length || keys.some(key => typeof options[key] !== "string")) {
      throw new Error("Invalid Windows Update arguments");
    }
    if (request) {
      if (!/^[1-9][0-9]*$/u.test(options.revision)) throw new Error("Invalid revision");
      const update = await store.enqueueWindowsUpdate(options.session, options["update-id"], Number(options.revision));
      console.log(JSON.stringify({ ...update, status: "pending" }));
    } else {
      console.log(JSON.stringify(await store.windowsUpdateStatus(options.session)));
    }
  } else if (action === "exec") {
    if (!options.session || !options["command-file"]) throw new Error("--session and --command-file are required");
    const script = await readFile(options["command-file"], "utf8");
    const command = await store.enqueueCommand(options.session, script, integer(options["timeout-seconds"], undefined));
    const waitSeconds = integer(options["wait-seconds"], 180);
    const deadline = Date.now() + waitSeconds * 1000;
    let result = null;
    while (!result && Date.now() < deadline) {
      result = await store.readResult(options.session, command.id);
      if (!result) await sleep(1_000);
    }
    if (!result) {
      console.log(JSON.stringify({ commandId: command.id, status: "pending" }));
      process.exitCode = 2;
    } else {
      console.log(JSON.stringify(result));
      if (result.status !== "ok") process.exitCode = 3;
    }
  } else if (action === "revoke") {
    if (!options.session) throw new Error("--session is required");
    const session = await store.revoke(options.session);
    console.log(JSON.stringify({ sessionId: session.id, revoked: true, revokedAt: new Date(session.revokedAt).toISOString() }));
  } else {
    usage();
    process.exitCode = 1;
  }
} catch (error) {
  console.error(String(error?.message ?? error));
  usage();
  process.exitCode = 1;
}
