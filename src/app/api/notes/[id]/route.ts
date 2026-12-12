import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import sanitizeHtml from "sanitize-html";
import { requireUser } from "@/lib/auth/require-user";
import { query } from "@/lib/db/pool";

const uuidRegex = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const updateNoteSchema = z.object({
  title: z.string().min(1).max(500).optional(),
  content: z.string().max(50000).optional(),
});

export async function GET(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> },
) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const { id } = await params;
  if (!uuidRegex.test(id)) {
    return NextResponse.json({ error: "Invalid note ID" }, { status: 400 });
  }

  const result = await query<{
    id: string;
    title: string;
    content: string;
    created_at: string;
    updated_at: string;
  }>(
    `SELECT id, title, content, created_at, updated_at
     FROM notes
     WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL`,
    [id, auth.user.id],
  );

  if (result.rows.length === 0) {
    return NextResponse.json({ error: "Note not found" }, { status: 404 });
  }

  return NextResponse.json({ note: result.rows[0] });
}

export async function PUT(
  request: NextRequest,
  { params }: { params: Promise<{ id: string }> },
) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const { id } = await params;
  if (!uuidRegex.test(id)) {
    return NextResponse.json({ error: "Invalid note ID" }, { status: 400 });
  }

  const body = await request.json().catch(() => null);
  const parsed = updateNoteSchema.safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: "Invalid input" }, { status: 400 });
  }

  const updates: string[] = [];
  const values: unknown[] = [];
  let paramIndex = 1;

  if (parsed.data.title !== undefined) {
    const title = sanitizeHtml(parsed.data.title, { allowedTags: [], allowedAttributes: {} });
    updates.push(`title = $${paramIndex++}`);
    values.push(title);
  }

  if (parsed.data.content !== undefined) {
    const content = sanitizeHtml(parsed.data.content, {
      allowedTags: ["b", "i", "em", "strong", "a", "p", "br", "ul", "ol", "li", "h1", "h2", "h3"],
      allowedAttributes: { a: ["href"] },
    });
    updates.push(`content = $${paramIndex++}`);
    values.push(content);
  }

  if (updates.length === 0) {
    return NextResponse.json({ error: "No fields to update" }, { status: 400 });
  }

  updates.push("updated_at = NOW()");
  values.push(id, auth.user.id);

  const result = await query(
    `UPDATE notes SET ${updates.join(", ")}
     WHERE id = $${paramIndex++} AND user_id = $${paramIndex} AND deleted_at IS NULL
     RETURNING id, title, content, updated_at`,
    values,
  );

  if (result.rows.length === 0) {
    return NextResponse.json({ error: "Note not found" }, { status: 404 });
  }

  return NextResponse.json({ note: result.rows[0] });
}

export async function DELETE(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> },
) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const { id } = await params;
  if (!uuidRegex.test(id)) {
    return NextResponse.json({ error: "Invalid note ID" }, { status: 400 });
  }

  // Soft delete
  const result = await query(
    `UPDATE notes SET deleted_at = NOW()
     WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL`,
    [id, auth.user.id],
  );

  if (result.rowCount === 0) {
    return NextResponse.json({ error: "Note not found" }, { status: 404 });
  }

  return NextResponse.json({ ok: true });
}
