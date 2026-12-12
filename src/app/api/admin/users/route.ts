import { NextResponse } from "next/server";
import { requireUser } from "@/lib/auth/require-user";
import { query } from "@/lib/db/pool";

export async function GET() {
  const auth = await requireUser({ requiredRole: "admin" });
  if (!auth.ok) return auth.response;

  const result = await query<{
    id: string;
    email: string;
    name: string;
    role: string;
    active: boolean;
    mfa_enabled: boolean;
    created_at: string;
  }>(
    `SELECT id, email, name, role, active, mfa_enabled, created_at
     FROM users ORDER BY created_at DESC`,
  );

  return NextResponse.json({ users: result.rows });
}
