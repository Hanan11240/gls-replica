import { afterEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

vi.mock("server-only", () => ({}));

const { verifyCronSecret } = await import("./cron");

function requestWith(authorization?: string) {
  const headers = new Headers();
  if (authorization !== undefined) headers.set("authorization", authorization);
  return new NextRequest("https://example.test/api/cron/cleanup", { method: "POST", headers });
}

describe("verifyCronSecret", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("returns 503 when CRON_SECRET is not configured", () => {
    vi.stubEnv("CRON_SECRET", "");
    expect(verifyCronSecret(requestWith("Bearer anything"))?.status).toBe(503);
  });

  it("returns 401 without an authorization header", () => {
    vi.stubEnv("CRON_SECRET", "s3cret");
    expect(verifyCronSecret(requestWith())?.status).toBe(401);
  });

  it("returns 401 for a wrong token", () => {
    vi.stubEnv("CRON_SECRET", "s3cret");
    expect(verifyCronSecret(requestWith("Bearer wrong"))?.status).toBe(401);
    expect(verifyCronSecret(requestWith("s3cret"))?.status).toBe(401);
    expect(verifyCronSecret(requestWith("Bearer s3cret2"))?.status).toBe(401);
  });

  it("returns null for the correct bearer token", () => {
    vi.stubEnv("CRON_SECRET", "s3cret");
    expect(verifyCronSecret(requestWith("Bearer s3cret"))).toBeNull();
  });
});
