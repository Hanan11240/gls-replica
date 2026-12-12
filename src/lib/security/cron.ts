import "server-only";
import { createHash, timingSafeEqual } from "crypto";
import { NextResponse, type NextRequest } from "next/server";

/**
 * Checks the cron bearer token (CRON_SECRET) in constant time.
 * Returns an error response to send back, or null when the request is authorised.
 */
export function verifyCronSecret(request: NextRequest): NextResponse | null {
  const cronSecret = process.env.CRON_SECRET;
  if (!cronSecret) {
    return NextResponse.json({ error: "Cron not configured" }, { status: 503 });
  }

  const auth = request.headers.get("authorization") ?? "";
  // Hash both sides so the comparison runs on equal-length buffers and leaks nothing about length.
  const expected = createHash("sha256").update(`Bearer ${cronSecret}`).digest();
  const actual = createHash("sha256").update(auth).digest();
  if (!timingSafeEqual(expected, actual)) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }
  return null;
}
