import { NextResponse } from "next/server";

export async function GET() {
  return NextResponse.json({
    status: "alive",
    buildCommit: process.env.BUILD_COMMIT ?? "dev",
    timestamp: new Date().toISOString(),
  });
}
