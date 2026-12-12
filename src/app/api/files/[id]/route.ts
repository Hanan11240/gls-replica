import { NextRequest, NextResponse } from "next/server";
import { requireUser } from "@/lib/auth/require-user";
import { query } from "@/lib/db/pool";
import { generateDownloadUrl, deleteFile } from "@/lib/storage/blob";

const uuidRegex = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export async function GET(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> },
) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const { id } = await params;
  if (!uuidRegex.test(id)) {
    return NextResponse.json({ error: "Invalid file ID" }, { status: 400 });
  }

  const result = await query<{ blob_path: string; file_name: string; content_type: string }>(
    `SELECT blob_path, file_name, content_type FROM files
     WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL`,
    [id, auth.user.id],
  );

  if (result.rows.length === 0) {
    return NextResponse.json({ error: "File not found" }, { status: 404 });
  }

  const url = await generateDownloadUrl(result.rows[0].blob_path);

  return NextResponse.json({
    url,
    fileName: result.rows[0].file_name,
    contentType: result.rows[0].content_type,
  });
}

export async function DELETE(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> },
) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const { id } = await params;
  if (!uuidRegex.test(id)) {
    return NextResponse.json({ error: "Invalid file ID" }, { status: 400 });
  }

  const result = await query<{ blob_path: string }>(
    `UPDATE files SET deleted_at = NOW()
     WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL
     RETURNING blob_path`,
    [id, auth.user.id],
  );

  if (result.rows.length === 0) {
    return NextResponse.json({ error: "File not found" }, { status: 404 });
  }

  await deleteFile(result.rows[0].blob_path);

  return NextResponse.json({ ok: true });
}
