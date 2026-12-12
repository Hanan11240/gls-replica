import { NextResponse } from "next/server";
import { requireUser } from "@/lib/auth/require-user";
import { query } from "@/lib/db/pool";
import {
  generateSecret,
  encryptSeed,
  totpUri,
  generateRecoveryCodes,
  hashRecoveryCode,
} from "@/lib/auth/mfa";

export async function POST() {
  const auth = await requireUser({ requiredRole: "admin" });
  if (!auth.ok) return auth.response;

  const user = auth.user;

  // Generate TOTP secret
  const secret = generateSecret();
  const sealed = encryptSeed(secret, user.id);
  const uri = totpUri(secret, user.email);

  // Generate recovery codes
  const codes = generateRecoveryCodes(10);

  // Store encrypted seed (pending verification)
  await query(
    `INSERT INTO mfa_seeds (user_id, encrypted_seed, last_used_step, verified, created_at)
     VALUES ($1, $2, 0, FALSE, NOW())
     ON CONFLICT (user_id) DO UPDATE SET encrypted_seed = $2, last_used_step = 0, verified = FALSE`,
    [user.id, sealed],
  );

  // Store hashed recovery codes
  await query("DELETE FROM mfa_recovery_codes WHERE user_id = $1", [user.id]);

  for (const code of codes) {
    const hashed = hashRecoveryCode(code);
    await query(
      `INSERT INTO mfa_recovery_codes (user_id, code_hash, used, created_at)
       VALUES ($1, $2, FALSE, NOW())`,
      [user.id, hashed],
    );
  }

  return NextResponse.json({
    totpUri: uri,
    recoveryCodes: codes,
  });
}
