import "server-only";
import { publicSiteOrigin } from "@/lib/security/runtime-config";

const MUTATING_METHODS = new Set(["POST", "PUT", "PATCH", "DELETE"]);

export function isSameOrigin(requestOrigin: string | null): boolean {
  if (!requestOrigin) return false;
  const expected = publicSiteOrigin();
  return requestOrigin === expected;
}

export function requireSameOrigin(request: Request): Response | null {
  if (!MUTATING_METHODS.has(request.method)) return null;
  if (!request.url.includes("/api/")) return null;

  const origin = request.headers.get("origin");
  if (!origin) {
    return new Response(JSON.stringify({ error: "Missing Origin header" }), {
      status: 403,
      headers: { "Content-Type": "application/json" },
    });
  }

  if (!isSameOrigin(origin)) {
    return new Response(JSON.stringify({ error: "Origin mismatch" }), {
      status: 403,
      headers: { "Content-Type": "application/json" },
    });
  }

  return null;
}
