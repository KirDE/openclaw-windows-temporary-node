import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { RelayStore } from "../server/state.mjs";

async function fixture(t) {
  const root = await mkdtemp(path.join(tmpdir(), "powershell-relay-test-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const store = new RelayStore(root);
  await store.init();
  return store;
}

test("join codes enroll exactly once", async (t) => {
  const store = await fixture(t);
  const { session, joinCode } = await store.createSession();
  const enrollment = await store.enroll(joinCode, { computerName: "PC", userName: "User", isAdmin: false, psVersion: "5.1" });
  assert.equal(enrollment.session.id, session.id);
  assert.ok(enrollment.clientToken.length > 30);
  await assert.rejects(() => store.enroll(joinCode), /already used/u);
});

test("authenticated client receives a command and returns one result", async (t) => {
  const store = await fixture(t);
  const { session, joinCode } = await store.createSession({ commandTimeoutSeconds: 42 });
  const { clientToken } = await store.enroll(joinCode);
  const command = await store.enqueueCommand(session.id, "Get-Date");
  assert.deepEqual(await store.nextCommand(session.id, clientToken), command);
  await assert.rejects(() => store.nextCommand(session.id, "wrong"), /Unauthorized/u);
  await store.saveResult(session.id, clientToken, { commandId: command.id, status: "ok", output: "done" });
  assert.equal((await store.readResult(session.id, command.id)).output, "done");
  assert.equal(await store.nextCommand(session.id, clientToken), null);
});

test("revocation immediately blocks polling and results", async (t) => {
  const store = await fixture(t);
  const { session, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode);
  await store.revoke(session.id);
  await assert.rejects(() => store.nextCommand(session.id, clientToken), /ENOENT/u);
});

test("trusted sessions remain active until the client closes them", async (t) => {
  const store = await fixture(t);
  const { session, joinCode } = await store.createSession({ ttlMs: null, requiresApproval: false });
  assert.equal(session.expiresAt, null);
  assert.equal(session.requiresApproval, false);
  assert.ok(session.joinExpiresAt > session.createdAt);

  const { clientToken } = await store.enroll(joinCode);
  const enrolled = await store.readSession(session.id);
  enrolled.joinExpiresAt = 0;
  await store.writeSession(enrolled);
  await store.pruneExpired();
  assert.equal((await store.authenticate(session.id, clientToken)).expiresAt, null);

  await store.close(session.id, clientToken);
  await assert.rejects(() => store.readSession(session.id), /ENOENT/u);
});

test("unused trusted sessions are removed when the join code expires", async (t) => {
  const store = await fixture(t);
  const { session } = await store.createSession({ ttlMs: null });
  session.joinExpiresAt = 0;
  await store.writeSession(session);
  await store.pruneExpired();
  await assert.rejects(() => store.readSession(session.id), /ENOENT/u);
});

test("scripts and result payloads are bounded", async (t) => {
  const store = await fixture(t);
  const { session, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode);
  await assert.rejects(() => store.enqueueCommand(session.id, "x".repeat(262_145)), /262144/u);
  const command = await store.enqueueCommand(session.id, "hostname");
  await assert.rejects(
    () => store.saveResult(session.id, clientToken, { commandId: command.id, status: "ok", output: "x".repeat(1024 * 1024 + 1) }),
    /1 MiB/u,
  );
});

const updateId = "12345678-9abc-4def-8123-456789012345";

test("Windows Update requires a capable client, exact identity and exclusive admission", async (t) => {
  const store = await fixture(t);
  const legacy = await store.createSession();
  await assert.rejects(store.enqueueWindowsUpdate(legacy.session.id, updateId, 42), /not connected/u);
  await store.enroll(legacy.joinCode);
  await assert.rejects(store.enqueueWindowsUpdate(legacy.session.id, updateId, 42), /does not support/u);
  const { session: { id, expiresAt }, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
  for (const [guid, revision] of [["bad", 1], [updateId, 0], [updateId, 2147483648], [updateId, "42"], [updateId, 1.5]]) {
    await assert.rejects(store.enqueueWindowsUpdate(id, guid, revision), /Invalid/u);
  }
  const command = await store.enqueueCommand(id, "Get-Date");
  await assert.rejects(store.enqueueWindowsUpdate(id, updateId, 42), /empty queue/u);
  await store.saveResult(id, clientToken, { commandId: command.id, status: "ok" });
  const update = await store.enqueueWindowsUpdate(id, updateId, 42);
  assert.equal(update.expiresAt, expiresAt);
  await assert.rejects(store.enqueueCommand(id, "Get-Date"), /reserved/u);
  await assert.rejects(store.enqueueWindowsUpdate(id, updateId, 43), /reserved/u);
  await store.nextCommand(id, clientToken);
  await assert.rejects(store.saveResult(id, clientToken, { commandId: update.id, status: "verified" }), /Invalid/u);
  await store.saveResult(id, clientToken, { commandId: update.id, status: "denied" });
  assert.equal((await store.windowsUpdateStatus(id)).status, "denied");
  await assert.rejects(store.authenticate(id, clientToken), /ENOENT/u);
});

test("concurrent operators cannot mix scripts with an update", async (t) => {
  const store = await fixture(t);
  const { session: { id }, joinCode } = await store.createSession();
  await store.enroll(joinCode, { windowsUpdate: true });
  const results = await Promise.allSettled([
    new RelayStore(store.root).enqueueCommand(id, "Get-Date"),
    store.enqueueWindowsUpdate(id, updateId, 42),
  ]);
  assert.equal(results.filter(r => r.status === "fulfilled").length, 1);
  assert.match(results.find(r => r.status === "rejected").reason.message, /busy|reserved|empty queue/u);
});

test("a live queue owner excludes both writers and a killed owner releases the queue", async (t) => {
  const store = await fixture(t);
  const { session: { id }, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
  const owner = spawn(process.execPath, ["--input-type=module", "--eval", `
    import { writeFileSync, writeSync } from "node:fs";
    import path from "node:path";
    const { RelayStore } = await import(process.argv[1]);
    await new RelayStore(process.argv[2]).withQueue(process.argv[3], async (session, directory) => {
      // Simulate process death between atomicJson's write and rename.
      writeFileSync(path.join(directory, "a".repeat(24) + ".json." + process.pid + "." + "b".repeat(24) + ".tmp"), "{");
      writeSync(1, "locked");
      await new Promise(resolve => setTimeout(resolve, 30000));
    });
  `, new URL("../server/state.mjs", import.meta.url).href, store.root, id],
  { stdio: ["ignore", "pipe", "inherit"] });
  const exited = once(owner, "exit");
  try {
    const ready = await Promise.race([once(owner.stdout, "data"), exited]);
    assert.equal(String(ready[0]), "locked");
    await assert.rejects(store.enqueueCommand(id, "Get-Date"), /Queue busy/u);
    await assert.rejects(store.enqueueWindowsUpdate(id, updateId, 42), /Queue busy/u);
    assert.equal(await store.nextCommand(id, clientToken), null);
  } finally {
    owner.kill("SIGKILL"); // No JS finally handler can release the lock.
    const [code, signal] = await exited;
    assert.ok(signal || code !== 0, "the owner must exit without completing its callback");
  }
  const successor = spawn(process.execPath, [
    "operator.mjs", "windows-update", "--session", id, "--update-id", updateId, "--revision", "42",
  ], {
    env: { ...process.env, OPENCLAW_POWERSHELL_RELAY_DIR: store.root },
    stdio: ["ignore", "ignore", "inherit"],
  });
  assert.deepEqual(await once(successor, "exit"), [0, null]);
  await assert.rejects(store.enqueueCommand(id, "Get-Date"), /reserved/u);
  const update = await store.nextCommand(id, clientToken);
  assert.equal(update.updateId, updateId);
  assert.equal(update.revision, 42);
});

test("close or revoke during approval leaves no command channel or success", async (t) => {
  const store = await fixture(t);
  for (const action of ["close", "revoke"]) {
    const { session: { id }, joinCode } = await store.createSession();
    const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
    const update = await store.enqueueWindowsUpdate(id, updateId, 42);
    await store.nextCommand(id, clientToken);
    await store[action](id, clientToken);
    await assert.rejects(store.startWindowsUpdate(id, clientToken, { commandId: update.id, updateId, revision: 42 }), /ENOENT/u);
    assert.equal((await store.windowsUpdateStatus(id)).status, "interrupted");
  }
});

test("even trusted sessions and retained receipts expire within 24 hours", async (t) => {
  const store = await fixture(t);
  const clock = t.mock.method(Date, "now", () => 1800000000000);
  const ids = [];
  for (const complete of [true, false]) {
    const { session: { id }, joinCode } = await store.createSession({ ttlMs: null, requiresApproval: false });
    const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
    const update = await store.enqueueWindowsUpdate(id, updateId, 42);
    assert.equal(update.expiresAt, Date.now() + 86400000);
    await store.nextCommand(id, clientToken); // lost GET
    assert.deepEqual(await new RelayStore(store.root).nextCommand(id, clientToken), update);
    const start = { commandId: update.id, updateId, revision: 42 };
    if (complete) {
      const prepare = { ...start, bootAt: update.createdAt - 10000 };
      const { proof } = await store.prepareWindowsUpdate(id, clientToken, prepare);
      await store.reportWindowsUpdate(proof, { ...prepare, sessionId: id, status: "ready" });
      const starts = await Promise.allSettled([store.startWindowsUpdate(id, clientToken, start),
        new RelayStore(store.root).startWindowsUpdate(id, clientToken, start)]);
      assert.equal(starts.filter(r => r.status === "fulfilled").length, 1);
      assert.equal(await store.nextCommand(id, clientToken), null);
      await store.saveResult(id, clientToken, { commandId: update.id, status: "verified" });
      assert.equal((await store.windowsUpdateStatus(id)).status, "verified");
    }
    ids.push(id);
    if (!complete) {
      clock.mock.mockImplementation(() => update.expiresAt);
      await assert.rejects(store.startWindowsUpdate(id, clientToken, start), /expired/u);
      await assert.rejects(store.nextCommand(id, clientToken), /expired/u);
    }
  }
  await store.pruneExpired();
  for (const id of ids) await assert.rejects(store.windowsUpdateStatus(id), /ENOENT/u);
});

test("startup consent is scoped to the exact revision and cannot extend the window", async (t) => {
  const store = await fixture(t);
  const { session: { id }, joinCode } = await store.createSession({ ttlMs: null, requiresApproval: false });
  const updateConsent = { updateId, revision: 42, until: Date.now() + 900000 };
  await store.enroll(joinCode, { windowsUpdate: true, updateConsent });
  await assert.rejects(store.enqueueWindowsUpdate(id, updateId, 43), /consent/u);
  await assert.rejects(store.enqueueWindowsUpdate(id, updateId.replace("123", "abc"), 42), /consent/u);
  const update = await store.enqueueWindowsUpdate(id, updateId, 42);
  assert.equal(update.expiresAt, updateConsent.until);
});

test("post-reboot authority ends on revoke or expiry, including after relay deletion", async (t) => {
  const store = await fixture(t);
  let now = 1800000000000;
  t.mock.method(Date, "now", () => now);
  for (const action of ["revoked", "expired", "unverified"]) {
    const { session: { id }, joinCode } = await store.createSession();
    const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
    const update = await store.enqueueWindowsUpdate(id, updateId, 42);
    await store.nextCommand(id, clientToken);
    const start = { commandId: update.id, updateId, revision: 42 };
    const prepare = { ...start, bootAt: now - 10000 };
    const { proof } = await store.prepareWindowsUpdate(id, clientToken, prepare);
    await store.reportWindowsUpdate(proof, { ...prepare, sessionId: id, status: "ready" });
    await store.startWindowsUpdate(id, clientToken, start);
    const report = { ...start, sessionId: id, status: "unverified", bootAt: now + 500 };
    await assert.rejects(store.reportWindowsUpdate(proof, report), /Unauthorized/u);
    await store.saveResult(id, clientToken, { commandId: update.id, status: "reboot_required" });
    now += 1000;
    if (action === "revoked") {
      await store.revoke(id);
      assert.equal((await store.windowsUpdateStatus(id)).status, "interrupted");
    } else if (action === "expired") {
      now = update.expiresAt;
    } else {
      await store.reportWindowsUpdate(proof, report);
      assert.equal((await store.windowsUpdateStatus(id)).status, "unverified");
    }
    await assert.rejects(store.reportWindowsUpdate(proof, { ...report, status: "verified" }), /Unauthorized/u);
    await assert.rejects(store.saveResult(id, clientToken, { commandId: update.id, status: "reboot_required" }),
      /Unauthorized|ENOENT/u);
  }
});
