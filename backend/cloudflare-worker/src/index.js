const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, If-None-Match",
};

function jsonResponse(data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

function contentTypeForKey(key) {
  const lower = key.toLowerCase();
  if (lower.endsWith(".glb")) return "model/gltf-binary";
  if (lower.endsWith(".gltf")) return "model/gltf+json";
  if (lower.endsWith(".png")) return "image/png";
  if (lower.endsWith(".webp")) return "image/webp";
  if (lower.endsWith(".jpg") || lower.endsWith(".jpeg")) return "image/jpeg";
  if (lower.endsWith(".json")) return "application/json; charset=utf-8";
  return "application/octet-stream";
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const path = url.pathname;
    const origin = url.origin;

    if (path === "/" || path === "/api/health") {
      return jsonResponse({
        ok: true,
        service: "mehndi-ar-r2-backend",
        tier: "cloudflare-free-r2-worker",
        endpoints: ["/api/catalog", "/api/models", "/assets/{key}"],
      });
    }

    // 1. Dynamic catalog manifest with absolute CDN asset URLs
    if (path === "/api/catalog") {
      const obj = await env.MEHNDI_BUCKET.get("catalog.json");
      if (!obj) {
        return jsonResponse({ error: "catalog.json not found in R2 bucket" }, 404);
      }
      const raw = await obj.json();
      const designs = (raw.designs || []).map((d) => ({
        ...d,
        textureUrl: `${origin}/assets/${d.textureKey}`,
        glbUrl: `${origin}/assets/${d.glbKey}`,
      }));

      return jsonResponse(
        {
          version: raw.version || 1,
          baseModelGlbUrl: raw.baseModelGlbKey
            ? `${origin}/assets/${raw.baseModelGlbKey}`
            : null,
          designs,
        },
        200,
        { "Cache-Control": "public, max-age=300" }
      );
    }

    // 2. Live listing of all 3D .glb models stored in R2
    if (path === "/api/models") {
      const listed = await env.MEHNDI_BUCKET.list({ prefix: "models/" });
      const models = (listed.objects || []).map((o) => ({
        key: o.key,
        size: o.size,
        uploaded: o.uploaded,
        url: `${origin}/assets/${o.key}`,
      }));
      return jsonResponse({ count: models.length, models });
    }

    // 3. Zero-egress streaming of .glb models & Mehndi PNG textures from R2
    if (path.startsWith("/assets/")) {
      const key = decodeURIComponent(path.slice("/assets/".length));
      if (!key || key.includes("..")) {
        return jsonResponse({ error: "Invalid asset key" }, 400);
      }

      const obj = await env.MEHNDI_BUCKET.get(key);
      if (!obj) {
        return jsonResponse({ error: `Asset not found: ${key}` }, 404);
      }

      const headers = new Headers(CORS_HEADERS);
      obj.writeHttpMetadata(headers);
      headers.set("Content-Type", contentTypeForKey(key));
      headers.set("ETag", obj.httpEtag);
      headers.set("Cache-Control", "public, max-age=86400");
      return new Response(obj.body, { status: 200, headers });
    }

    return jsonResponse({ error: "Not found" }, 404);
  },
};
