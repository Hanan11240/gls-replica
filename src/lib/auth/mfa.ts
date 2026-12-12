import "server-only";
import { createHmac, createCipheriv, createDecipheriv, randomBytes, timingSafeEqual } from "crypto";
import { cookies } from "next/headers";
import { getConfig } from "@/lib/security/runtime-config";
import { query } from "@/lib/db/pool";

const TOTP_STEP = 30;
const TOTP_DIGITS = 6;
const TOTP_WINDOW = 1; // +-1 step
const MFA_COOKIE = "notes_mfa_verified";
const MFA_COOKIE_MAX_AGE = 12 * 60 * 60; // 12 hours

function getMfaKey(): Buffer {
  return Buffer.from(getConfig().MFA_ENCRYPTION_KEY, "base64");
}

// AES-256-GCM encryption with context-bound AAD
export function encryptSeed(seed: Buffer, userId: string): string {
  const key = getMfaKey();
  const iv = randomBytes(12);
  const aad = Buffer.from(`mfa-seed:${userId}`, "utf8");
  const cipher = createCipheriv("aes-256-gcm", key, iv, { authTagLength: 16 });
  cipher.setAAD(aad);
  const encrypted = Buffer.concat([cipher.update(seed), cipher.final()]);
  const tag = cipher.getAuthTag();
  // format: iv:tag:ciphertext (all base64)
  return `${iv.toString("base64")}:${tag.toString("base64")}:${encrypted.toString("base64")}`;
}

export function decryptSeed(sealed: string, userId: string): Buffer {
  const key = getMfaKey();
  const parts = sealed.split(":");
  if (parts.length !== 3) throw new Error("Invalid sealed seed format");
  const iv = Buffer.from(parts[0], "base64");
  const tag = Buffer.from(parts[1], "base64");
  const encrypted = Buffer.from(parts[2], "base64");
  const aad = Buffer.from(`mfa-seed:${userId}`, "utf8");
  const decipher = createDecipheriv("aes-256-gcm", key, iv, { authTagLength: 16 });
  decipher.setAAD(aad);
  decipher.setAuthTag(tag);
  return Buffer.concat([decipher.update(encrypted), decipher.final()]);
}

export function generateSecret(): Buffer {
  return randomBytes(20); // 160-bit TOTP secret
}

function dynamicTruncate(hmacResult: Buffer): number {
  const offset = hmacResult[hmacResult.length - 1] & 0x0f;
  const code =
    ((hmacResult[offset] & 0x7f) << 24) |
    ((hmacResult[offset + 1] & 0xff) << 16) |
    ((hmacResult[offset + 2] & 0xff) << 8) |
    (hmacResult[offset + 3] & 0xff);
  return code % 10 ** TOTP_DIGITS;
}

export function generateTOTP(secret: Buffer, counter: number): string {
  const buf = Buffer.alloc(8);
  buf.writeBigUInt64BE(BigInt(counter));
  const hmac = createHmac("sha1", secret).update(buf).digest();
  const code = dynamicTruncate(hmac);
  return code.toString().padStart(TOTP_DIGITS, "0");
}

export function currentStep(): number {
  return Math.floor(Date.now() / 1000 / TOTP_STEP);
}

export function verifyTOTP(secret: Buffer, code: string, lastUsedStep: number): { valid: boolean; step: number } {
  const now = currentStep();
  for (let offset = -TOTP_WINDOW; offset <= TOTP_WINDOW; offset++) {
    const step = now + offset;
    if (step <= lastUsedStep) continue; // replay guard
    const expected = generateTOTP(secret, step);
    if (constantTimeEqual(code, expected)) {
      return { valid: true, step };
    }
  }
  return { valid: false, step: 0 };
}

function constantTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  const bufA = Buffer.from(a, "utf8");
  const bufB = Buffer.from(b, "utf8");
  return timingSafeEqual(bufA, bufB);
}

// Recovery codes
export function generateRecoveryCodes(count = 10): string[] {
  const codes: string[] = [];
  for (let i = 0; i < count; i++) {
    const raw = randomBytes(5).toString("hex"); // 10 hex chars
    codes.push(`${raw.slice(0, 5)}-${raw.slice(5)}`);
  }
  return codes;
}

export function hashRecoveryCode(code: string): string {
  return createHmac("sha256", "recovery").update(code.replace("-", "")).digest("hex");
}

export async function verifyRecoveryCode(userId: string, code: string): Promise<boolean> {
  const hashed = hashRecoveryCode(code);
  const result = await query(
    `UPDATE mfa_recovery_codes SET used = TRUE, used_at = NOW()
     WHERE user_id = $1 AND code_hash = $2 AND used = FALSE
     RETURNING id`,
    [userId, hashed],
  );
  return result.rowCount !== null && result.rowCount > 0;
}

// TOTP URI for QR code generation
export function totpUri(secret: Buffer, email: string): string {
  const b32 = base32Encode(secret);
  const issuer = "GLSReplica";
  return `otpauth://totp/${encodeURIComponent(issuer)}:${encodeURIComponent(email)}?secret=${b32}&issuer=${encodeURIComponent(issuer)}&algorithm=SHA1&digits=${TOTP_DIGITS}&period=${TOTP_STEP}`;
}

function base32Encode(buffer: Buffer): string {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = 0;
  let value = 0;
  let output = "";
  for (const byte of buffer) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      output += alphabet[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) {
    output += alphabet[(value << (5 - bits)) & 31];
  }
  return output;
}

// MFA cookie management
export async function setMfaCookie(sessionId: string, userId: string): Promise<void> {
  const isProduction = getConfig().NODE_ENV === "production";
  const binding = createHmac("sha256", getConfig().AUTH_SECRET)
    .update(`mfa:${sessionId}:${userId}`)
    .digest("hex");

  const payload = JSON.stringify({ purpose: "mfa-verified", binding, userId, ts: Date.now() });
  const token = Buffer.from(payload).toString("base64url");

  const cookieStore = await cookies();
  cookieStore.set(MFA_COOKIE, token, {
    httpOnly: true,
    secure: isProduction,
    sameSite: "strict",
    path: "/",
    maxAge: MFA_COOKIE_MAX_AGE,
  });
}

export async function verifyMfaCookie(sessionId: string, userId: string): Promise<boolean> {
  const cookieStore = await cookies();
  const token = cookieStore.get(MFA_COOKIE)?.value;
  if (!token) return false;

  try {
    const payload = JSON.parse(Buffer.from(token, "base64url").toString("utf8"));
    if (payload.purpose !== "mfa-verified") return false;
    if (payload.userId !== userId) return false;

    const expectedBinding = createHmac("sha256", getConfig().AUTH_SECRET)
      .update(`mfa:${sessionId}:${userId}`)
      .digest("hex");

    return constantTimeEqual(payload.binding, expectedBinding);
  } catch {
    return false;
  }
}
