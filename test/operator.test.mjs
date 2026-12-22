import { RelayStore } from "../server/state.mjs";
import assert from "node:assert/strict";
import { execFile as execFileCallback } from "node:child_process";
import { mkdtemp, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import test from "node:test";

const execFile = promisify(execFileCallback);
const operatorPath = path.resolve("operator.mjs");

async function fixture(t) {
  const root = await mkdtemp(path.join(tmpdir(), "powershell-operator-test-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  return { ...process.env, OPENCLAW_POWERSHELL_RELAY_DIR: root };
}

test("operator creates a trusted session with explicit flags", async (t) => {
  const env = await fixture(t);
  const { stdout } = await execFile(process.execPath, [
    operatorPath,
    "create",
    "--no-expiry",
    "--no-confirmation",
    "--timeout-seconds",
    "900",
  ], { env });
  const created = JSON.parse(stdout);
  assert.equal(created.expiresAt, null);
  assert.equal(created.requiresApproval, false);
  assert.ok(created.joinCodeExpiresAt);

  const status = JSON.parse((await execFile(process.execPath, [
    operatorPath,
    "status",
    "--session",
    created.sessionId,
  ], { env })).stdout);
  assert.equal(status.expiresAt, null);
  assert.equal(status.requiresApproval, false);
});

test("operator creates a numeric code only when asked", async (t) => {
  const env = await fixture(t);
  const create = async (...args) => JSON.parse((await execFile(process.execPath, [operatorPath, "create", ...args], { env })).stdout);
  assert.match((await create("--simple-code", "--ttl-minutes", "120")).joinCode, /^\d{3}-\d{3}-\d{3}$/u);
  assert.match((await create()).joinCode, /^.{8}-.{8}$/u);
  await assert.rejects(create("--simple-code", "123"), /takes no value/u);
});

test("operator returns a paste-ready command only for a safe Relay address", async (t) => {
  const env = await fixture(t);
  const create = async (...args) => JSON.parse((await execFile(process.execPath, [operatorPath, "create", ...args], { env })).stdout);
  const url = "https://gateway.example.com:8443/temporary-powershell";
  const { joinCode, connectCommand } = await create("--relay-url", `${url}/`);
  assert.equal(connectCommand,
    `& ([ScriptBlock]::Create((Invoke-RestMethod '${url}/client.ps1'))) -RelayUrl '${url}' -JoinCode '${joinCode}'`);
  assert.equal(Object.hasOwn(await create(), "connectCommand"), false);
  const bad = ["http://gateway.example.com/temporary-powershell", "https://gateway.example.com", `${url}'; calc; '`,
    `${url}?x=1`, "https://user:pass@gateway.example.com/temporary-powershell"];
  await Promise.all([...bad.map(value => ["--relay-url", value]), ["--relay-url"]]
    .map(args => assert.rejects(create(...args), /must look like/u)));
  await assert.rejects(create("--relay-url", url, "--simple-code"), /cannot be combined/u);
  assert.equal((await readdir(path.join(env.OPENCLAW_POWERSHELL_RELAY_DIR, "sessions"))).length, 2);
});

test("operator rejects contradictory expiry options", async (t) => {
  const env = await fixture(t);
  await assert.rejects(
    () => execFile(process.execPath, [
      operatorPath,
      "create",
      "--no-expiry",
      "--ttl-minutes",
      "30",
    ], { env }),
    /cannot be combined/u,
  );
});

test("operator can request only an exact update and read the outcome after close", async (t) => {
  const env = await fixture(t);
  const store = new RelayStore(env.OPENCLAW_POWERSHELL_RELAY_DIR);
  const { session: { id }, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
  const args = [operatorPath, "windows-update", "--session", id,
    "--update-id", "12345678-9ABC-4DEF-8123-456789012345", "--revision", "42"];
  for (const extra of ["--command-file", "--no-confirmation", "--url", "--timeout-seconds"]) {
    await assert.rejects(execFile(process.execPath, [...args, extra, "bad"], { env }), /Invalid/u);
  }
  const command = JSON.parse((await execFile(process.execPath, args, { env })).stdout);
  assert.equal(command.status, "pending");
  assert.equal(command.updateId, args[5].toLowerCase());
  assert.equal(command.revision, 42);
  const sessionStatus = async () => JSON.parse((await execFile(process.execPath,
    [operatorPath, "status", "--session", id], { env })).stdout);
  assert.equal((await sessionStatus()).mode, "temporary");
  await store.nextCommand(id, clientToken);
  const start = { commandId: command.id, updateId: command.updateId, revision: 42 };
  const prepare = { ...start, bootAt: command.createdAt - 10000 };
  const { proof } = await store.prepareWindowsUpdate(id, clientToken, prepare);
  await store.reportWindowsUpdate(proof, { ...prepare, sessionId: id, status: "ready" });
  await store.startWindowsUpdate(id, clientToken, start);
  assert.equal((await sessionStatus()).mode, "maintenance");
  await store.saveResult(id, clientToken, { commandId: command.id, status: "not_ready" });
  const status = JSON.parse((await execFile(process.execPath,
    [operatorPath, "windows-update-status", "--session", id], { env })).stdout);
  assert.equal(status.status, "not_ready");
  assert.equal(status.id, command.id);
});
