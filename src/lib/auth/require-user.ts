import "server-only";
import { getSessionFromCookie, validateSession, type DbUser, type SessionPayload } from "./session";
import { query } from "@/lib/db/pool";

const ACTING_MAX_DURATION_MS = 2 * 60 * 60 * 1000; // 2 hours

export interface AuthenticatedUser {
  id: string;
  email: string;
  name: string;
  role: string;
  mfaEnabled: boolean;
  isActing: boolean;
  actingAs?: string;
  originalAdmin?: DbUser;
}

export type RequireUserResult =
  | { ok: true; user: AuthenticatedUser }
  | { ok: false; response: Response };

export async function requireUser(
  options: { requiredRole?: string; blockWhileActing?: boolean } = {},
): Promise<RequireUserResult> {
  const session = await getSessionFromCookie();
  if (!session) {
    return {
      ok: false,
      response: new Response(JSON.stringify({ error: "Not authenticated" }), {
        status: 401,
        headers: { "Content-Type": "application/json" },
      }),
    };
  }

  const user = await validateSession(session);
  if (!user) {
    return {
      ok: false,
      response: new Response(JSON.stringify({ error: "Session invalid" }), {
        status: 401,
        headers: { "Content-Type": "application/json" },
      }),
    };
  }

  let authenticatedUser: AuthenticatedUser = {
    id: user.id,
    email: user.email,
    name: user.name,
    role: user.role,
    mfaEnabled: user.mfa_enabled,
    isActing: false,
  };

  // Handle acting-as (impersonation)
  if (session.actingAs) {
    if (options.blockWhileActing) {
      return {
        ok: false,
        response: new Response(
          JSON.stringify({ error: "This action is blocked while acting as another user" }),
          { status: 403, headers: { "Content-Type": "application/json" } },
        ),
      };
    }

    // Verify acting session hasn't expired
    if (session.actingStart && Date.now() - session.actingStart > ACTING_MAX_DURATION_MS) {
      return {
        ok: false,
        response: new Response(
          JSON.stringify({ error: "Acting session expired" }),
          { status: 403, headers: { "Content-Type": "application/json" } },
        ),
      };
    }

    // Re-validate the original admin
    const adminResult = await query<DbUser>(
      `SELECT id, email, name, role, active, session_version, mfa_enabled
       FROM users WHERE id = $1`,
      [session.sub],
    );
    const admin = adminResult.rows[0];
    if (!admin || !admin.active || admin.role !== "admin") {
      return {
        ok: false,
        response: new Response(
          JSON.stringify({ error: "Original admin session invalid" }),
          { status: 403, headers: { "Content-Type": "application/json" } },
        ),
      };
    }

    // Load the target user
    const targetResult = await query<DbUser>(
      `SELECT id, email, name, role, active, session_version, mfa_enabled
       FROM users WHERE id = $1`,
      [session.actingAs],
    );
    const target = targetResult.rows[0];
    if (!target || !target.active) {
      return {
        ok: false,
        response: new Response(
          JSON.stringify({ error: "Target user not found or inactive" }),
          { status: 403, headers: { "Content-Type": "application/json" } },
        ),
      };
    }

    authenticatedUser = {
      id: target.id,
      email: target.email,
      name: target.name,
      role: target.role,
      mfaEnabled: target.mfa_enabled,
      isActing: true,
      actingAs: target.id,
      originalAdmin: admin,
    };
  }

  // Check required role
  if (options.requiredRole && authenticatedUser.role !== options.requiredRole) {
    return {
      ok: false,
      response: new Response(JSON.stringify({ error: "Insufficient permissions" }), {
        status: 403,
        headers: { "Content-Type": "application/json" },
      }),
    };
  }

  return { ok: true, user: authenticatedUser };
}
