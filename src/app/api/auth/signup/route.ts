import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import { randomUUID } from "crypto";
import { query } from "@/lib/db/pool";
import { hashPassword, validatePasswordStrength } from "@/lib/auth/password";
import { createSessionToken, setSessionCookie } from "@/lib/auth/session";

const signupSchema = z.object({
  name: z.string().min(1).max(200),
  email: z.string().email(),
  password: z.string(),
});

export async function POST(request: NextRequest) {
  const body = await request.json().catch(() => null);
  const parsed = signupSchema.safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: "Invalid input" }, { status: 400 });
  }

  const { name, email, password } = parsed.data;

  const strengthError = validatePasswordStrength(password);
  if (strengthError) {
    return NextResponse.json({ error: strengthError }, { status: 400 });
  }

  // Check for existing user
  const existing = await query(
    "SELECT id FROM users WHERE email = $1",
    [email.toLowerCase()],
  );
  if (existing.rows.length > 0) {
    return NextResponse.json({ error: "Email already registered" }, { status: 409 });
  }

  const id = randomUUID();
  const passwordHash = await hashPassword(password);

  // Role is ALWAYS "user" — public signup cannot create administrators
  await query(
    `INSERT INTO users (id, name, email, password_hash, role, active, session_version, mfa_enabled, created_at, updated_at)
     VALUES ($1, $2, $3, $4, 'user', TRUE, 1, FALSE, NOW(), NOW())`,
    [id, name, email.toLowerCase(), passwordHash],
  );

  const token = await createSessionToken({
    sub: id,
    role: "user",
    sessionVersion: 1,
  });

  await setSessionCookie(token);

  return NextResponse.json({
    user: { id, email: email.toLowerCase(), name, role: "user", mfaEnabled: false },
  }, { status: 201 });
}
