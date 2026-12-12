import { NextResponse } from "next/server";
import { checkConnection } from "@/lib/db/pool";
import { verifySchemaIntegrity } from "@/lib/db/client-binding";

export async function GET() {
  try {
    const dbOk = await checkConnection();
    if (!dbOk) {
      return NextResponse.json({ ready: false, reason: "database unreachable" }, { status: 503 });
    }

    const schemaOk = await verifySchemaIntegrity();
    if (!schemaOk) {
      return NextResponse.json({ ready: false, reason: "schema mismatch" }, { status: 503 });
    }

    return NextResponse.json({ ready: true });
  } catch {
    return NextResponse.json({ ready: false, reason: "check failed" }, { status: 503 });
  }
}
