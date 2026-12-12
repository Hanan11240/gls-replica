import "server-only";
import {
  createSessionToken,
  setSessionCookie,
  setAdminReturnCookie,
  getAdminReturnToken,
  verifySessionToken,
  getSessionFromCookie,
  clearSessionCookie,
  type SessionPayload,
  type DbUser,
} from "./session";
import { query } from "@/lib/db/pool";

const BLOCKED_ACTIONS_WHILE_ACTING = new Set([
  "change-password",
  "delete-account",
  "update-billing",
  "manage-mfa",
]);

export function isBlockedWhileActing(action: string): boolean {
  return BLOCKED_ACTIONS_WHILE_ACTING.has(action);
}

export async function startActingAs(
  adminSession: SessionPayload,
  targetUserId: string,
): Promise<{ success: boolean; error?: string }> {
  // Verify admin is actually an admin
  const adminResult = await query<DbUser>(
    `SELECT id, email, name, role, active, session_version, mfa_enabled
     FROM users WHERE id = $1 AND role = 'admin' AND active = TRUE`,
    [adminSession.sub],
  );

  if (adminResult.rows.length === 0) {
    return { success: false, error: "Not an active admin" };
  }

  // Cannot act as yourself
  if (adminSession.sub === targetUserId) {
    return { success: false, error: "Cannot act as yourself" };
  }

  // Verify target exists and is active
  const targetResult = await query<{ id: string; role: string }>(
    "SELECT id, role FROM users WHERE id = $1 AND active = TRUE",
    [targetUserId],
  );

  if (targetResult.rows.length === 0) {
    return { success: false, error: "Target user not found or inactive" };
  }

  // Cannot act as another admin
  if (targetResult.rows[0].role === "admin") {
    return { success: false, error: "Cannot act as another admin" };
  }

  // Save admin's current session for return
  const adminToken = await createSessionToken(adminSession);
  await setAdminReturnCookie(adminToken);

  // Create acting session
  const actingToken = await createSessionToken({
    sub: adminSession.sub,
    role: adminSession.role,
    sessionVersion: adminSession.sessionVersion,
    actingAs: targetUserId,
    actingStart: Date.now(),
  });

  await setSessionCookie(actingToken);

  return { success: true };
}

export async function stopActing(): Promise<{ success: boolean; error?: string }> {
  const returnToken = await getAdminReturnToken();
  if (!returnToken) {
    await clearSessionCookie();
    return { success: false, error: "No admin return session found" };
  }

  const adminSession = await verifySessionToken(returnToken);
  if (!adminSession) {
    await clearSessionCookie();
    return { success: false, error: "Admin return session expired" };
  }

  // Restore admin session
  const freshToken = await createSessionToken({
    sub: adminSession.sub,
    role: adminSession.role,
    sessionVersion: adminSession.sessionVersion,
  });

  await setSessionCookie(freshToken);

  return { success: true };
}
