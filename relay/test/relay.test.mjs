// Runs the relay locally and checks it end to end: npm test
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";

const KEY = "test-key-0123456789";
const PORT = 8799;
const base = `http://127.0.0.1:${PORT}`;
const auth = { Authorization: `Bearer ${KEY}` };
let server;

const sync = async (since, items = [], headers = auth) => {
  const r = await fetch(`${base}/sync`, { method: "POST", headers, body: JSON.stringify({ since, items }) });
  return { status: r.status, ...(await r.json()) };
};

before(async () => {
  const state = mkdtempSync(join(tmpdir(), "relay-"));
  server = spawn("npx", ["wrangler", "dev", "--port", PORT, "--ip", "127.0.0.1", "--persist-to", state, "--var", `SYNC_KEY:${KEY}`], { stdio: "ignore", detached: true });
  for (let i = 0; i < 120; i++) {
    try {
      if ((await fetch(base)).ok) return;
    } catch {}
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("relay did not start");
});
after(() => process.kill(-server.pid));

test("needs the key", async () => {
  assert.match(await (await fetch(base)).text(), /is running\.$/);
  assert.equal((await sync(0, [], {})).status, 401);
  assert.equal((await sync(0, [], { Authorization: "Bearer nope" })).status, 401);
  assert.equal((await fetch(`${base}/kindle`)).status, 401);
  assert.equal((await fetch(`${base}/live`)).status, 401);
});

test("newest edit wins, deletions travel", async () => {
  const a = await sync(0, [{ id: "task/1", u: 100, v: "A" }]);
  assert.deepEqual(a.items, []);
  assert.deepEqual((await sync(0)).items, [{ id: "task/1", u: 100, v: "A" }]);
  // An older edit loses and the sender gets the winner back.
  assert.deepEqual((await sync(0, [{ id: "task/1", u: 90, v: "old" }])).items, [{ id: "task/1", u: 100, v: "A" }]);
  // Sending the same thing again changes nothing.
  assert.equal((await sync(a.seq, [{ id: "task/1", u: 100, v: "A" }])).seq, a.seq);
  await sync(a.seq, [{ id: "task/1", u: 110, v: null }]);
  assert.deepEqual((await sync(a.seq)).items, [{ id: "task/1", u: 110, v: null }]);
  // A stale copy can't bring it back.
  assert.deepEqual((await sync(0, [{ id: "task/1", u: 100, v: "A" }])).items, [{ id: "task/1", u: 110, v: null }]);
  // A cursor from another relay means "send everything".
  assert.equal((await sync(9999)).items.length, 1);
});

test("refuses bad input", async () => {
  assert.equal((await sync(0, [{ id: "x", u: "1", v: "A" }])).status, 400);
  assert.equal((await sync(0, [{ id: "x", u: 1, v: { a: 1 } }])).status, 400);
  assert.equal((await fetch(`${base}/sync`, { method: "POST", headers: auth, body: "{" })).status, 400);
});

test("tells connected devices at once", async () => {
  const ws = new WebSocket(`ws://127.0.0.1:${PORT}/live`, { headers: auth });
  const got = [];
  let wake;
  ws.onmessage = (e) => (got.push(JSON.parse(e.data)), wake?.());
  const next = (n) => new Promise((r) => { (wake = () => got.length >= n && r())(); });
  await next(1);
  const started = Date.now();
  const { seq } = await sync(0, [{ id: "timer", u: 200, v: '{"active":{"title":"ECG"},"updatedAt":"x"}' }]);
  await next(2);
  assert.equal(got[1].seq, seq);
  assert.ok(Date.now() - started < 1000);
  ws.close();
});

test("desk display feed", async () => {
  await sync(0, [{ id: "feed", u: 200, v: '{"tasks":[]}' }]);
  const r = await (await fetch(`${base}/kindle`, { headers: auth })).json();
  assert.equal(r.timer.title, "ECG");
  assert.deepEqual(r.plan, { tasks: [] });
  assert.ok(Math.abs(r.now - Date.now() / 1000) < 5);
});
