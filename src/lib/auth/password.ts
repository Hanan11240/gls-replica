import "server-only";
import bcrypt from "bcryptjs";
import { query } from "@/lib/db/pool";

const BCRYPT_COST = 12;
const MIN_PASSWORD_LENGTH = 10;

const DUMMY_HASH = "$2a$12$LJ3m4ys3Lg1J7G9T7VZQxu1234567890123456789012345678";

export function validatePasswordStrength(password: string): string | null {
  if (password.length < MIN_PASSWORD_LENGTH) {
    return `Password must be at least ${MIN_PASSWORD_LENGTH} characters`;
  }
  return null;
}

export async function hashPassword(password: string): Promise<string> {
  return bcrypt.hash(password, BCRYPT_COST);
}

export async function verifyPassword(
  password: string,
  hash: string | null,
): Promise<boolean> {
  // timing equalization: always compare, even if no user found
  const target = hash ?? DUMMY_HASH;
  return bcrypt.compare(password, target);
}

export async function rotateSessionVersion(userId: string): Promise<number> {
  const result = await query<{ session_version: number }>(
    `UPDATE users
     SET session_version = session_version + 1, updated_at = NOW()
     WHERE id = $1
     RETURNING session_version`,
    [userId],
  );
  return result.rows[0].session_version;
}

export async function changePassword(
  userId: string,
  newPassword: string,
): Promise<number> {
  const strengthError = validatePasswordStrength(newPassword);
  if (strengthError) throw new Error(strengthError);

  const hashed = await hashPassword(newPassword);

  const result = await query<{ session_version: number }>(
    `UPDATE users
     SET password_hash = $2, session_version = session_version + 1, updated_at = NOW()
     WHERE id = $1
     RETURNING session_version`,
    [hashed, userId],
  );

  if (result.rows.length === 0) throw new Error("User not found");
  return result.rows[0].session_version;
}
