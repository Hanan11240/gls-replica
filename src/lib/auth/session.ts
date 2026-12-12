import "server-only";
import { SignJWT, jwtVerify, errors } from "jose";
import { cookies } from "next/headers";
import { query } from "@/lib/db/pool";
import { getConfig } from "@/lib/security/runtime-config";

const SESSION_COOKIE = "notes_session";
const ADMIN_RETURN_COOKIE = "notes_admin_return";
const SESSION_DURATION_SECONDS = 7 * 24 * 60 * 60; // 7 days

export interface SessionPayload {
  sub: string; // user id
  role: string;
  sessionVersion: number;
  actingAs?: string;
  actingStart?: number;
}

function getSecretKey(): Uint8Array {
  return new TextEncoder().encode(getConfig().AUTH_SECRET);
}

function audience(): string {
  return `app:${getConfig().CLIENT_ID}`;
}

export async function createSessionToken(payload: SessionPayload): Promise<string> {
  return new SignJWT({ ...payload })
    .setProtectedHeader({ alg: "HS256" })
    .setIssuedAt()
    .setExpirationTime(`${SESSION_DURATION_SECONDS}s`)
    .setAudience(audience())
    .setIssuer("gls-replica")
    .sign(getSecretKey());
}

export async function verifySessionToken(token: string): Promise<SessionPayload | null> {
  try {
    const { payload } = await jwtVerify(token, getSecretKey(), {
      algorithms: ["HS256"],
      audience: audience(),
      issuer: "gls-replica",
    });

    if (!payload.sub || !payload.role || payload.sessionVersion === undefined) {
      return null;
    }

    return {
      sub: payload.sub as string,
      role: payload.role as string,
      sessionVersion: payload.sessionVersion as number,
      actingAs: payload.actingAs as string | undefined,
      actingStart: payload.actingStart as number | undefined,
    };
  } catch (err) {
    if (err instanceof errors.JWTExpired) return null;
    if (err instanceof errors.JWTClaimValidationFailed) return null;
    if (err instanceof errors.JWSSignatureVerificationFailed) return null;
    return null;
  }
}

export async function setSessionCookie(token: string): Promise<void> {
  const isProduction = getConfig().NODE_ENV === "production";
  const cookieStore = await cookies();
  cookieStore.set(SESSION_COOKIE, token, {
    httpOnly: true,
    secure: isProduction,
    sameSite: "lax",
    path: "/",
    maxAge: SESSION_DURATION_SECONDS,
  });
}

export async function clearSessionCookie(): Promise<void> {
  const cookieStore = await cookies();
  cookieStore.set(SESSION_COOKIE, "", {
    httpOnly: true,
    path: "/",
    maxAge: 0,
  });
  cookieStore.set(ADMIN_RETURN_COOKIE, "", {
    httpOnly: true,
    path: "/",
    maxAge: 0,
  });
}

export async function getSessionFromCookie(): Promise<SessionPayload | null> {
  const cookieStore = await cookies();
  const token = cookieStore.get(SESSION_COOKIE)?.value;
  if (!token) return null;
  return verifySessionToken(token);
}

export async function setAdminReturnCookie(token: string): Promise<void> {
  const isProduction = getConfig().NODE_ENV === "production";
  const cookieStore = await cookies();
  cookieStore.set(ADMIN_RETURN_COOKIE, token, {
    httpOnly: true,
    secure: isProduction,
    sameSite: "lax",
    path: "/",
    maxAge: 2 * 60 * 60, // 2 hours
  });
}

export async function getAdminReturnToken(): Promise<string | null> {
  const cookieStore = await cookies();
  return cookieStore.get(ADMIN_RETURN_COOKIE)?.value ?? null;
}

export interface DbUser {
  id: string;
  email: string;
  name: string;
  role: string;
  active: boolean;
  session_version: number;
  mfa_enabled: boolean;
}

export async function getUserFromDb(userId: string): Promise<DbUser | null> {
  const result = await query<DbUser>(
    `SELECT id, email, name, role, active, session_version, mfa_enabled
     FROM users WHERE id = $1`,
    [userId],
  );
  return result.rows[0] ?? null;
}

export async function validateSession(session: SessionPayload): Promise<DbUser | null> {
  const user = await getUserFromDb(session.sub);
  if (!user) return null;
  if (!user.active) return null;
  if (user.session_version !== session.sessionVersion) return null;
  return user;
}
