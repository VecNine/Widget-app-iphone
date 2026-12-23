export interface Env {
  CONFIG_KV: KVNamespace;
  API_TOKEN: string;
}

const CONFIG_KEY = "user-config-v1";
const MAX_BODY_BYTES = 64 * 1024;

interface StoredEnvelope {
  etag: string;
  updatedAt: string;
  payload: string;
}

/**
 * Constant-time string comparison to avoid leaking API_TOKEN via timing.
 */
function timingSafeEqual(a: string, b: string): boolean {
  const encoder = new TextEncoder();
  const bufA = encoder.encode(a);
  const bufB = encoder.encode(b);
  if (bufA.byteLength !== bufB.byteLength) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < bufA.byteLength; i++) {
    diff |= bufA[i] ^ bufB[i];
  }
  return diff === 0;
}

function isAuthorized(request: Request, env: Env): boolean {
  if (!env.API_TOKEN || env.API_TOKEN.length < 16) {
    return false;
  }
  const header = request.headers.get("Authorization") ?? "";
  if (!header.startsWith("Bearer ")) {
    return false;
  }
  const provided = header.slice("Bearer ".length).trim();
  return timingSafeEqual(provided, env.API_TOKEN);
}

async function computeETag(payload: string): Promise<string> {
  const bytes = new TextEncoder().encode(payload);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  const hex = Array.from(new Uint8Array(digest))
    .slice(0, 16)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return `"${hex}"`;
}

function jsonResponse(body: unknown, status = 200, extraHeaders: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...extraHeaders,
    },
  });
}

export async function handleRequest(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);

  if (url.pathname === "/health" && request.method === "GET") {
    return jsonResponse({ status: "ok" });
  }

  if (url.pathname !== "/v1/config") {
    return jsonResponse({ error: "Not found" }, 404);
  }

  if (!isAuthorized(request, env)) {
    return jsonResponse({ error: "Unauthorized" }, 401);
  }

  if (request.method === "GET") {
    const raw = await env.CONFIG_KV.get(CONFIG_KEY);
    if (!raw) {
      return new Response(null, { status: 404 });
    }

    const envelope = JSON.parse(raw) as StoredEnvelope;
    const ifNoneMatch = request.headers.get("If-None-Match")?.trim();
    if (ifNoneMatch && ifNoneMatch === envelope.etag) {
      return new Response(null, {
        status: 304,
        headers: {
          ETag: envelope.etag,
          "Cache-Control": "no-cache",
        },
      });
    }

    return new Response(envelope.payload, {
      status: 200,
      headers: {
        "Content-Type": "application/json; charset=utf-8",
        ETag: envelope.etag,
        "X-Updated-At": envelope.updatedAt,
        "Cache-Control": "no-cache",
      },
    });
  }

  if (request.method === "PUT") {
    const payload = await request.text();
    const byteLength = new TextEncoder().encode(payload).byteLength;
    if (byteLength === 0 || byteLength > MAX_BODY_BYTES) {
      return jsonResponse({ error: "Payload empty or exceeds 64 KB limit" }, 413);
    }

    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(payload) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: "Invalid JSON body" }, 400);
    }

    if (typeof parsed !== "object" || parsed === null || typeof parsed.schemaVersion !== "number") {
      return jsonResponse({ error: "JSON object must contain numeric schemaVersion" }, 400);
    }

    const normalizedPayload = JSON.stringify(parsed);
    const etag = await computeETag(normalizedPayload);
    const updatedAt = new Date().toISOString();
    const envelope: StoredEnvelope = { etag, updatedAt, payload: normalizedPayload };

    await env.CONFIG_KV.put(CONFIG_KEY, JSON.stringify(envelope));
    return jsonResponse({ status: "saved", etag, updatedAt }, 200, { ETag: etag });
  }

  return jsonResponse({ error: "Method not allowed" }, 405, { Allow: "GET, PUT" });
}

export default {
  fetch: handleRequest,
};
