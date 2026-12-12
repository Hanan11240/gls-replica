import { NextRequest, NextResponse } from "next/server";
import { query } from "@/lib/db/pool";

export async function POST(request: NextRequest) {
  const cronSecret = process.env.CRON_SECRET;
  if (!cronSecret) {
    return NextResponse.json({ error: "Cron not configured" }, { status: 503 });
  }

  const auth = request.headers.get("authorization");
  if (!auth || auth !== `Bearer ${cronSecret}`) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  // Clean up expired login attempts (older than 1 hour)
  const loginResult = await query(
    "DELETE FROM login_attempts WHERE attempted_at < NOW() - INTERVAL '1 hour'",
  );

  // Clean up soft-deleted notes (older than 30 days)
  const notesResult = await query(
    "DELETE FROM notes WHERE deleted_at IS NOT NULL AND deleted_at < NOW() - INTERVAL '30 days'",
  );

  // Clean up soft-deleted files (older than 30 days)
  const filesResult = await query(
    "DELETE FROM files WHERE deleted_at IS NOT NULL AND deleted_at < NOW() - INTERVAL '30 days'",
  );

  return NextResponse.json({
    cleaned: {
      loginAttempts: loginResult.rowCount ?? 0,
      notes: notesResult.rowCount ?? 0,
      files: filesResult.rowCount ?? 0,
    },
    timestamp: new Date().toISOString(),
  });
}
