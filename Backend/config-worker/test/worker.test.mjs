import test from "node:test";
import assert from "node:assert/strict";
import { handleRequest } from "../src/index.ts";

class InMemoryKV {
  #store = new Map();
  async get(key) {
    return this.#store.has(key) ? this.#store.get(key) : null;
  }
  async put(key, value) {
    this.#store.set(key, value);
  }
}

const TOKEN = "test-super-secret-token-123456";

function makeEnv() {
  return {
    CONFIG_KV: new InMemoryKV(),
    API_TOKEN: TOKEN,
  };
}

test("GET /health returns ok without auth", async () => {
  const res = await handleRequest(new Request("https://example.workers.dev/health"), makeEnv());
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { status: "ok" });
});

test("rejects unauthorized requests with 401", async () => {
  const env = makeEnv();
  const res = await handleRequest(new Request("https://example.workers.dev/v1/config"), env);
  assert.equal(res.status, 401);

  const badRes = await handleRequest(
    new Request("https://example.workers.dev/v1/config", {
      headers: { Authorization: "Bearer wrong-token" },
    }),
    env
  );
  assert.equal(badRes.status, 401);
});

test("PUT saves config, GET returns payload + ETag, conditional GET returns 304", async () => {
  const env = makeEnv();
  const auth = { Authorization: `Bearer ${TOKEN}` };

  const initialGet = await handleRequest(
    new Request("https://example.workers.dev/v1/config", { headers: auth }),
    env
  );
  assert.equal(initialGet.status, 404);

  const payload = {
    schemaVersion: 1,
    activeModules: { transit: true },
    transit: { slots: [{ stopUID: "bus:646-09", activeLines: ["173", "179"] }] },
  };

  const putRes = await handleRequest(
    new Request("https://example.workers.dev/v1/config", {
      method: "PUT",
      headers: { ...auth, "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    }),
    env
  );
  assert.equal(putRes.status, 200);
  const etag = putRes.headers.get("ETag");
  assert.ok(etag && etag.startsWith('"'));

  const getRes = await handleRequest(
    new Request("https://example.workers.dev/v1/config", { headers: auth }),
    env
  );
  assert.equal(getRes.status, 200);
  assert.equal(getRes.headers.get("ETag"), etag);
  assert.deepEqual(await getRes.json(), payload);

  const cachedGet = await handleRequest(
    new Request("https://example.workers.dev/v1/config", {
      headers: { ...auth, "If-None-Match": etag },
    }),
    env
  );
  assert.equal(cachedGet.status, 304);
  assert.equal(await cachedGet.text(), "");
});

test("rejects invalid JSON and missing schemaVersion", async () => {
  const env = makeEnv();
  const auth = { Authorization: `Bearer ${TOKEN}` };

  const invalidJson = await handleRequest(
    new Request("https://example.workers.dev/v1/config", {
      method: "PUT",
      headers: auth,
      body: "{broken",
    }),
    env
  );
  assert.equal(invalidJson.status, 400);

  const missingVersion = await handleRequest(
    new Request("https://example.workers.dev/v1/config", {
      method: "PUT",
      headers: auth,
      body: JSON.stringify({ activeModules: {} }),
    }),
    env
  );
  assert.equal(missingVersion.status, 400);
});
