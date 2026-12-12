import { NextRequest, NextResponse } from "next/server";
import { randomUUID } from "crypto";
import { requireUser } from "@/lib/auth/require-user";
import { uploadFile } from "@/lib/storage/blob";
import { query } from "@/lib/db/pool";

const MAX_FILE_SIZE = 10 * 1024 * 1024; // 10 MB
const ALLOWED_TYPES = new Set([
  "image/jpeg",
  "image/png",
  "image/gif",
  "image/webp",
  "application/pdf",
  "text/plain",
]);

export async function POST(request: NextRequest) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const formData = await request.formData().catch(() => null);
  if (!formData) {
    return NextResponse.json({ error: "Invalid form data" }, { status: 400 });
  }

  const file = formData.get("file") as File | null;
  if (!file) {
    return NextResponse.json({ error: "No file provided" }, { status: 400 });
  }

  if (file.size > MAX_FILE_SIZE) {
    return NextResponse.json({ error: "File too large (max 10 MB)" }, { status: 400 });
  }

  if (!ALLOWED_TYPES.has(file.type)) {
    return NextResponse.json({ error: "File type not allowed" }, { status: 400 });
  }

  const buffer = Buffer.from(await file.arrayBuffer());
  const { fileId, blobPath } = await uploadFile(buffer, file.type, file.name);

  const id = randomUUID();
  await query(
    `INSERT INTO files (id, user_id, file_name, blob_path, content_type, size_bytes, created_at)
     VALUES ($1, $2, $3, $4, $5, $6, NOW())`,
    [id, auth.user.id, file.name, blobPath, file.type, file.size],
  );

  return NextResponse.json(
    { file: { id, fileId, fileName: file.name, contentType: file.type, size: file.size } },
    { status: 201 },
  );
}
