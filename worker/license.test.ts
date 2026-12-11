import assert from "node:assert/strict";
import test from "node:test";
import { UsageGate } from "./src/index.js";

class MemoryStorage {
  values = new Map<string, unknown>();
  get(key: string) { return this.values.get(key); }
  put(key: string, value: unknown) { this.values.set(key, value); }
}

test("a manual Pro code binds to one device and expires", async () => {
  const gate = new UsageGate({ storage: new MemoryStorage() });
  const call = (body: unknown) => gate.fetch(new Request("https://usage.internal", { method: "POST", body: JSON.stringify(body) }));
  assert.equal((await call({ type: "user_issue", username: "jiana", keyHash: "key-a", expiresAt: 2_000 })).status, 200);
  assert.equal((await call({ type: "user_redeem", keyHash: "wrong", deviceHash: "device-a", now: 1_000 })).status, 401);
  assert.equal((await call({ type: "user_redeem", keyHash: "key-a", deviceHash: "device-a", now: 1_000 })).status, 200);
  assert.equal((await call({ type: "user_redeem", keyHash: "key-a", deviceHash: "device-b", now: 1_000 })).status, 409);

  const expired = new UsageGate({ storage: new MemoryStorage() });
  const issue = await expired.fetch(new Request("https://usage.internal", { method: "POST", body: JSON.stringify({ type: "user_issue", username: "jiana", keyHash: "key-a", expiresAt: 2_000 }) }));
  assert.equal(issue.status, 200);
  const redeem = await expired.fetch(new Request("https://usage.internal", { method: "POST", body: JSON.stringify({ type: "user_redeem", keyHash: "key-a", deviceHash: "device-a", now: 2_001 }) }));
  assert.equal(redeem.status, 410);
});
