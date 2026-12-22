import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { Readable } from "node:stream";
import test from "node:test";
import { createRelayHandler } from "../server/http.mjs";
import { RelayStore } from "../server/state.mjs";

class Response extends EventEmitter {
  headers = {};
  chunks = [];
  setHeader(name, value) { this.headers[name] = value; }
  end(chunk) { if (chunk) this.chunks.push(Buffer.from(chunk)); this.emit("finish"); }
  json() { return JSON.parse(Buffer.concat(this.chunks).toString("utf8")); }
}

function request(method, url, body, headers = {}) {
  const value = body === undefined ? [] : [Buffer.from(JSON.stringify(body))];
  const req = Readable.from(value);
  req.method = method;
  req.url = url;
  req.headers = headers;
  return req;
}

async function fixture(t) {
  const root = await mkdtemp(path.join(tmpdir(), "powershell-http-test-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const store = new RelayStore(root);
  await store.init();
  return { store, handler: createRelayHandler({ store }) };
}

test("serves the PowerShell client without caching", async (t) => {
  const { handler } = await fixture(t);
  const res = new Response();
  await handler(request("GET", "/temporary-powershell/client.ps1"), res);
  assert.equal(res.statusCode, 200);
  assert.equal(res.headers["cache-control"], "no-store");
  const client = Buffer.concat(res.chunks).toString("utf8");
  assert.match(client, /Temporary support session connected/u);
  assert.match(client, /Parameter\(Mandatory = \$true\)/u);
  assert.match(client, /PSObject\.Properties\['id'\]/u);
  assert.match(client, /requiresApproval/u);
  assert.match(client, /Trusted session: commands run without confirmation/u);
  assert.doesNotMatch(client, /-not \$command\.id/u);
  assert.doesNotMatch(client, /RelayUrl\s*=/u);
});

test("the numeric code limit is reported as 429", async (t) => {
  const { handler } = await fixture(t);
  const codes = [];
  for (let index = 0; index < 21; index += 1) {
    const res = new Response();
    await handler(request("POST", "/temporary-powershell/v1/enroll", { joinCode: "123 456 789" }), res);
    codes.push(res.statusCode);
  }
  assert.deepEqual(codes, [...Array(20).fill(400), 429]);
});

test("trusted enrollment advertises no expiry and no confirmation", async (t) => {
  const { store, handler } = await fixture(t);
  const created = await store.createSession({ ttlMs: null, requiresApproval: false });
  const enrollRes = new Response();
  await handler(request("POST", "/temporary-powershell/v1/enroll", {
    joinCode: created.joinCode,
    client: { computerName: "PC" },
  }), enrollRes);
  assert.equal(enrollRes.statusCode, 200);
  assert.equal(enrollRes.json().expiresAt, null);
  assert.equal(enrollRes.json().requiresApproval, false);
});

test("returns an empty successful response while no command is queued", async (t) => {
  const { store, handler } = await fixture(t);
  const created = await store.createSession();
  const enrollRes = new Response();
  await handler(request("POST", "/temporary-powershell/v1/enroll", {
    joinCode: created.joinCode,
    client: { computerName: "PC" },
  }), enrollRes);
  const enrollment = enrollRes.json();

  const pollRes = new Response();
  await handler(request(
    "GET",
    `/temporary-powershell/v1/commands?session=${enrollment.sessionId}`,
    undefined,
    { authorization: `Bearer ${enrollment.clientToken}` },
  ), pollRes);

  assert.equal(pollRes.statusCode, 204);
  assert.equal(Buffer.concat(pollRes.chunks).length, 0);
});

test("a lost result acknowledgement can be retried only in the active authenticated session", async (t) => {
  const { store, handler } = await fixture(t);
  const { session, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode);
  const command = await store.enqueueCommand(session.id, "Get-Date");
  const url = `/temporary-powershell/v1/results?session=${session.id}`;
  const headers = { authorization: `Bearer ${clientToken}` };
  const result = { commandId: command.id, status: "ok", output: "done" };
  async function post(body, auth = headers) {
    const res = new Response();
    await handler(request("POST", url, body, auth), res);
    return res;
  }

  await post(result); // The response never reaches the client.
  const saved = await store.readResult(session.id, command.id);
  assert.equal(saved.output, "done");
  assert.equal(await store.nextCommand(session.id, clientToken), null);
  assert.equal((await post(result, {})).statusCode, 401);
  const retry = await post(result);
  assert.equal(retry.statusCode, 200);
  assert.deepEqual(retry.json(), { ok: true });
  await post({ ...result, output: "replacement" });
  assert.deepEqual(await store.readResult(session.id, command.id), saved);
  await store.revoke(session.id);
  assert.equal((await post(result)).statusCode, 401);
});

test("enrollment, polling, result and close require the client token", async (t) => {
  const { store, handler } = await fixture(t);
  const created = await store.createSession();
  const enrollRes = new Response();
  await handler(request("POST", "/temporary-powershell/v1/enroll", { joinCode: created.joinCode, client: { computerName: "PC" } }), enrollRes);
  assert.equal(enrollRes.statusCode, 200);
  const enrollment = enrollRes.json();
  const command = await store.enqueueCommand(enrollment.sessionId, "Get-Date");

  const deniedRes = new Response();
  await handler(request("GET", `/temporary-powershell/v1/commands?session=${enrollment.sessionId}`), deniedRes);
  assert.equal(deniedRes.statusCode, 401);

  const headers = { authorization: `Bearer ${enrollment.clientToken}` };
  const pollRes = new Response();
  await handler(request("GET", `/temporary-powershell/v1/commands?session=${enrollment.sessionId}`, undefined, headers), pollRes);
  assert.equal(pollRes.json().id, command.id);

  const resultRes = new Response();
  await handler(request("POST", `/temporary-powershell/v1/results?session=${enrollment.sessionId}`, { commandId: command.id, status: "ok", output: "done" }, headers), resultRes);
  assert.equal(resultRes.statusCode, 200);

  const closeRes = new Response();
  await handler(request("POST", `/temporary-powershell/v1/close?session=${enrollment.sessionId}`, {}, headers), closeRes);
  assert.equal(closeRes.statusCode, 200);
  await assert.rejects(() => store.authenticate(enrollment.sessionId, enrollment.clientToken), /ENOENT/u);
});

test("Windows Update uses one authenticated handoff and returns a receipt after session deletion", async (t) => {
  const { store, handler } = await fixture(t);
  const { session: { id }, joinCode } = await store.createSession({ requiresApproval: false, ttlMs: null });
  const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
  const command = await store.enqueueWindowsUpdate(id, "12345678-9abc-4def-8123-456789012345", 42);
  const start = { commandId: command.id, updateId: command.updateId, revision: 42 };
  const outcome = { commandId: command.id, status: "reboot_required" };

  async function send(route, body, expected, token = clientToken) {
    const res = new Response();
    await handler(request(body ? "POST" : "GET", `/temporary-powershell/v1/${route}?session=${id}`,
      body, { authorization: `Bearer ${token}` }), res);
    assert.equal(res.statusCode, expected);
    if (expected === 200) return res.json();
  }

  await send("commands", null, 401, "wrong");
  await send("windows-update/start", start, 401);
  assert.deepEqual(await send("commands", null, 200), command);
  assert.equal(Object.hasOwn(command, "script"), false);
  // The first GET response can be lost before the foreground client sees it.
  assert.deepEqual(await send("commands", null, 200), command);
  await send("windows-update/start", start, 401, "wrong");
  await send("results", outcome, 400);
  await send("windows-update/start", { ...start, revision: 43 }, 400);
  await send("windows-update/start", { ...start, script: "unexpected" }, 400);
  await send("windows-update/start", start, 400);
  const preparation = { ...start, bootAt: command.createdAt - 10000 };
  await send("windows-update/prepare", preparation, 401, "wrong");
  await send("windows-update/prepare", { ...preparation, revision: 99 }, 400);
  const { proof } = await send("windows-update/prepare", preparation, 200);
  await send("windows-update/prepare", preparation, 400);
  await send("windows-update/start", start, 400);
  await send("commands", null, 401, proof);
  const probe = { ...preparation, sessionId: id, status: "ready" };
  async function report(body, key = proof, headers = {}) {
    const res = new Response();
    await handler(request("POST", "/temporary-powershell/v1/windows-update/report", body,
      { "x-update-proof": key, ...headers }), res);
    if (res.statusCode === 204) assert.equal(res.chunks.length, 0);
    return res.statusCode;
  }
  assert.equal(await report(probe, clientToken), 401);
  assert.equal(await report(probe, proof, { authorization: `Bearer ${clientToken}` }), 401);
  assert.equal(await report({ ...probe, bootAt: probe.bootAt + 1 }), 400);
  assert.equal(await report({ ...probe, script: "bad" }), 400);
  assert.equal(await report(probe), 204);
  assert.equal(await report(probe), 400);
  assert.deepEqual(await send("commands", null, 200), command);
  assert.deepEqual(await send("windows-update/start", start, 200), { commandId: command.id, expiresAt: command.expiresAt });
  assert.equal((await store.windowsUpdateStatus(id)).status, "maintenance");
  await send("windows-update/start", start, 400);
  await send("commands", null, 204);
  await send("results", outcome, 401, "wrong");
  await send("results", { ...outcome, status: "ok" }, 400);
  await send("results", { ...outcome, status: "denied" }, 400);
  await send("results", { ...outcome, output: "unexpected" }, 400);
  await send("results", { ...outcome, commandId: "0".repeat(24) }, 400);
  await send("results", outcome, 200); // ACK lost after receipt publication and session deletion.
  await send("commands", null, 401);
  await send("results", { ...outcome, status: "verified" }, 401);
  await assert.rejects(store.readSession(id), /ENOENT/u);
  const receipt = await new RelayStore(store.root).windowsUpdateStatus(id);
  assert.deepEqual(receipt, { ...command, status: "reboot_required", completedAt: receipt.completedAt });
  assert.ok(receipt.completedAt >= command.createdAt);
  const clock = t.mock.method(Date, "now", () => receipt.completedAt + 120000);
  await send("results", outcome, 401, "wrong");
  await send("results", outcome, 401, proof);
  await send("results", { ...outcome, commandId: "0".repeat(24) }, 401);
  await send("results", { ...outcome, output: "extra" }, 401);
  assert.deepEqual(await send("results", outcome, 200), { ok: true });
  assert.deepEqual(await store.windowsUpdateStatus(id), receipt);
  await send("commands", null, 401);
  await send("windows-update/start", start, 401);
  await send("close", {}, 401);
  await assert.rejects(store.readSession(id), /ENOENT/u);
  const final = { ...probe, status: "verified", bootAt: receipt.completedAt + 60000 };
  assert.equal(await report(final, clientToken), 401);
  assert.equal(await report({ ...final, commandId: "0".repeat(24) }), 400);
  assert.equal(await report({ ...final, revision: 43 }), 400);
  assert.equal(await report({ ...final, status: "ok" }), 400);
  assert.equal(await report({ ...final, bootAt: probe.bootAt }), 400);
  assert.equal(await report({ ...final, bootAt: Date.now() + 1 }), 400);
  assert.equal(await report({ ...final, output: "injected" }), 400);
  const progress = { ...final, status: "restart_pending", bootAt: final.bootAt - 30000 };
  assert.equal(await report(progress, clientToken), 401);
  assert.equal(await report({ ...progress, revision: 43 }), 400);
  assert.equal(await report({ ...progress, allowMultipleRestarts: true }), 400);
  const notice = { ...progress, status: "restart_notice" };
  assert.equal(await report(notice, clientToken), 401);
  assert.equal(await report({ ...notice, revision: 43 }), 400);
  assert.equal(await report(notice), 204);
  assert.equal(await report(notice), 204); // A failed local notification did not consume this boot.
  assert.deepEqual(await store.windowsUpdateStatus(id), receipt);
  assert.equal(await report(progress), 204); // ACK lost
  assert.equal(await report(notice), 409);
  assert.equal(await report(progress), 409);
  assert.equal(await report(final), 409);
  assert.deepEqual(await store.windowsUpdateStatus(id), receipt);
  clock.mock.mockImplementation(() => receipt.completedAt + 240000);
  final.bootAt = receipt.completedAt + 180000;
  assert.equal(await report(final), 204);
  assert.equal(await report(notice), 401);
  assert.equal(await report(progress), 401);
  await send("results", outcome, 401);
  assert.equal(await report({ ...final, status: "unverified" }), 401);
  assert.deepEqual(await store.windowsUpdateStatus(id),
    { ...command, status: "verified", bootAt: final.bootAt, completedAt: Date.now() });
  await send("commands", null, 401, proof);
});

test("lost script ACK across update reservation preserves the pending update", async (t) => {
  const { store, handler } = await fixture(t);
  const { session: { id }, joinCode } = await store.createSession();
  const { clientToken } = await store.enroll(joinCode, { windowsUpdate: true });
  const command = await store.enqueueCommand(id, "Get-Date");
  const result = { commandId: command.id, status: "ok", output: "done" };
  const url = `/temporary-powershell/v1/results?session=${id}`;
  async function send(body, token = clientToken) {
    const response = new Response();
    await handler(request("POST", url, body, { authorization: `Bearer ${token}` }), response);
    return response.statusCode;
  }
  assert.equal(await send(result), 200);
  const update = await store.enqueueWindowsUpdate(id, "12345678-9abc-4def-8123-456789012345", 42);
  assert.equal(await send(result, "wrong"), 401);
  assert.equal(await send(result), 200);
  assert.equal(await send({ ...result, output: "changed" }), 400);
  assert.equal(await send({ ...result, commandId: "b".repeat(24) }), 400);
  assert.deepEqual(await store.nextCommand(id, clientToken), update);
  assert.equal(await send(result), 200);
  assert.deepEqual(await store.nextCommand(id, clientToken), update);
  assert.equal((await store.windowsUpdateStatus(id)).status, "pending");
  assert.equal((await store.readResult(id, command.id)).output, "done");
});
