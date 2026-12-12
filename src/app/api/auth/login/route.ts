import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import { query } from "@/lib/db/pool";
import { verifyPassword } from "@/lib/auth/password";
import { createSessionToken, setSessionCookie } from "@/lib/auth/session";
import { isLockedOut, recordFailedAttempt, clearAttempts } from "@/lib/auth/rate-limit";

const loginSchema = z.object({
  email: z.string().email(),
  password: z.string().min(1),
});

export async function POST(request: NextRequest) {
  const body = await request.json().catch(() => null);
  const parsed = loginSchema.safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: "Invalid input" }, { status: 400 });
  }

  const { email, password } = parsed.data;
  const ip =
    request.headers.get("x-real-ip") ??
    request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ??
    "unknown";

  // Rate limit check
  const lockout = await isLockedOut(email, ip);
  if (lockout.locked) {
    return NextResponse.json({ error: lockout.reason }, { status: 429 });
  }

  // Look up user
  const result = await query<{
    id: string;
    email: string;
    name: string;
    role: string;
    password_hash: string;
    active: boolean;
    session_version: number;
    mfa_enabled: boolean;
  }>(
    "SELECT id, email, name, role, password_hash, active, session_version, mfa_enabled FROM users WHERE email = $1",
    [email.toLowerCase()],
  );

  const user = result.rows[0] ?? null;

  // Timing-safe verify (always runs even if user not found)
  const valid = await verifyPassword(password, user?.password_hash ?? null);

  if (!valid || !user) {
    await recordFailedAttempt(email.toLowerCase(), ip);
    return NextResponse.json({ error: "Invalid email or password" }, { status: 401 });
  }

  if (!user.active) {
    return NextResponse.json({ error: "Account is disabled" }, { status: 403 });
  }

  // Clear failed attempts on success
  await clearAttempts(email.toLowerCase());

  // Create session
  const token = await createSessionToken({
    sub: user.id,
    role: user.role,
    sessionVersion: user.session_version,
  });

  await setSessionCookie(token);

  return NextResponse.json({
    user: {
      id: user.id,
      email: user.email,
      name: user.name,
      role: user.role,
      mfaEnabled: user.mfa_enabled,
    },
  });
}
