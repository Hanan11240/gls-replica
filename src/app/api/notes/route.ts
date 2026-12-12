import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import sanitizeHtml from "sanitize-html";
import { randomUUID } from "crypto";
import { requireUser } from "@/lib/auth/require-user";
import { query } from "@/lib/db/pool";

const createNoteSchema = z.object({
  title: z.string().min(1).max(500),
  content: z.string().max(50000),
});

export async function GET() {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const result = await query<{
    id: string;
    title: string;
    content: string;
    created_at: string;
    updated_at: string;
  }>(
    `SELECT id, title, content, created_at, updated_at
     FROM notes
     WHERE user_id = $1 AND deleted_at IS NULL
     ORDER BY updated_at DESC`,
    [auth.user.id],
  );

  return NextResponse.json({ notes: result.rows });
}

export async function POST(request: NextRequest) {
  const auth = await requireUser();
  if (!auth.ok) return auth.response;

  const body = await request.json().catch(() => null);
  const parsed = createNoteSchema.safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: "Invalid input" }, { status: 400 });
  }

  const id = randomUUID();
  const title = sanitizeHtml(parsed.data.title, { allowedTags: [], allowedAttributes: {} });
  const content = sanitizeHtml(parsed.data.content, {
    allowedTags: ["b", "i", "em", "strong", "a", "p", "br", "ul", "ol", "li", "h1", "h2", "h3"],
    allowedAttributes: { a: ["href"] },
  });

  await query(
    `INSERT INTO notes (id, user_id, title, content, created_at, updated_at)
     VALUES ($1, $2, $3, $4, NOW(), NOW())`,
    [id, auth.user.id, title, content],
  );

  return NextResponse.json({ note: { id, title, content } }, { status: 201 });
}
