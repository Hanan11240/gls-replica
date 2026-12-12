import "server-only";
import { query } from "@/lib/db/pool";

const EMAIL_MAX_ATTEMPTS = 5;
const IP_MAX_ATTEMPTS = 20;
const LOCKOUT_MINUTES = 15;

export async function recordFailedAttempt(email: string, ip: string): Promise<void> {
  await query(
    `INSERT INTO login_attempts (email, ip_address, attempted_at)
     VALUES ($1, $2, NOW())`,
    [email, ip],
  );
}

export async function isLockedOut(email: string, ip: string): Promise<{ locked: boolean; reason?: string }> {
  const cutoff = `${LOCKOUT_MINUTES} minutes`;

  const emailResult = await query<{ count: string }>(
    `SELECT COUNT(*) AS count FROM login_attempts
     WHERE email = $1 AND attempted_at > NOW() - $2::interval`,
    [email, cutoff],
  );

  if (parseInt(emailResult.rows[0].count) >= EMAIL_MAX_ATTEMPTS) {
    return { locked: true, reason: "Too many failed attempts for this email" };
  }

  const ipResult = await query<{ count: string }>(
    `SELECT COUNT(*) AS count FROM login_attempts
     WHERE ip_address = $1 AND attempted_at > NOW() - $2::interval`,
    [ip, cutoff],
  );

  if (parseInt(ipResult.rows[0].count) >= IP_MAX_ATTEMPTS) {
    return { locked: true, reason: "Too many failed attempts from this IP" };
  }

  return { locked: false };
}

export async function clearAttempts(email: string): Promise<void> {
  await query("DELETE FROM login_attempts WHERE email = $1", [email]);
}
