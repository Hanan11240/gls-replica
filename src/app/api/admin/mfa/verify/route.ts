import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import { requireUser } from "@/lib/auth/require-user";
import { query } from "@/lib/db/pool";
import {
  decryptSeed,
  verifyTOTP,
  verifyRecoveryCode,
  setMfaCookie,
} from "@/lib/auth/mfa";
import { getSessionFromCookie } from "@/lib/auth/session";

const verifySchema = z.object({
  code: z.string().min(1),
  isRecoveryCode: z.boolean().default(false),
});

export async function POST(request: NextRequest) {
  const auth = await requireUser({ requiredRole: "admin" });
  if (!auth.ok) return auth.response;

  const body = await request.json().catch(() => null);
  const parsed = verifySchema.safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: "Invalid input" }, { status: 400 });
  }

  const { code, isRecoveryCode } = parsed.data;
  const user = auth.user;

  if (isRecoveryCode) {
    const valid = await verifyRecoveryCode(user.id, code);
    if (!valid) {
      return NextResponse.json({ error: "Invalid recovery code" }, { status: 401 });
    }

    const session = await getSessionFromCookie();
    if (session) {
      await setMfaCookie(session.sub, user.id);
    }

    return NextResponse.json({ verified: true, method: "recovery" });
  }

  // TOTP verification
  const seedResult = await query<{
    encrypted_seed: string;
    last_used_step: number;
    verified: boolean;
  }>(
    "SELECT encrypted_seed, last_used_step, verified FROM mfa_seeds WHERE user_id = $1",
    [user.id],
  );

  if (seedResult.rows.length === 0) {
    return NextResponse.json({ error: "MFA not set up" }, { status: 400 });
  }

  const { encrypted_seed, last_used_step, verified } = seedResult.rows[0];

  const secret = decryptSeed(encrypted_seed, user.id);
  const result = verifyTOTP(secret, code, last_used_step);

  if (!result.valid) {
    return NextResponse.json({ error: "Invalid code" }, { status: 401 });
  }

  // Update last used step (replay guard)
  await query(
    "UPDATE mfa_seeds SET last_used_step = $2 WHERE user_id = $1",
    [user.id, result.step],
  );

  // If first-time verification, mark as verified and enable MFA
  if (!verified) {
    await query("UPDATE mfa_seeds SET verified = TRUE WHERE user_id = $1", [user.id]);
    await query("UPDATE users SET mfa_enabled = TRUE, updated_at = NOW() WHERE id = $1", [user.id]);
  }

  const session = await getSessionFromCookie();
  if (session) {
    await setMfaCookie(session.sub, user.id);
  }

  return NextResponse.json({ verified: true, method: "totp", firstTime: !verified });
}
