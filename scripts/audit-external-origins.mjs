#!/usr/bin/env node
/**
 * audit-external-origins.mjs — External origin trust gate.
 *
 * Scans all TypeScript files in src/ for patterns that derive origins from
 * the incoming request (request.url, nextUrl.origin, new URL(request.url)).
 * Each site must be classified as safe or explicitly reviewed.
 *
 * Fails CI if any unreviewed request-derived origin use is found.
 */

import { readdir, readFile } from "node:fs/promises";
import { join, relative } from "node:path";

const SRC_DIR = join(process.cwd(), "src");

const PATTERNS = [
  { regex: /nextUrl\.origin/g, kind: "nextUrl.origin" },
  { regex: /new\s+URL\s*\(\s*request\.url/g, kind: "new URL(request.url)" },
  { regex: /request\.url/g, kind: "request.url" },
];

const SAFE_PATTERNS = [
  /publicSiteOrigin/,
  /SITE_URL/,
  /nextUrl\.pathname/,
  /nextUrl\.searchParams/,
  /url\.pathname/,
  /url\.searchParams/,
];

const REVIEWED_FILES = new Set([
  "src/middleware.ts",
  "src/lib/auth/csrf.ts", // request.url only decides whether the path is under /api/; origin is checked against publicSiteOrigin()
  "src/lib/auth/session.ts",
]);

async function findTsFiles(dir) {
  const results = [];
  let entries;
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch {
    return results;
  }
  for (const entry of entries) {
    const full = join(dir, entry.name);
    if (entry.isDirectory() && entry.name !== "node_modules") {
      results.push(...(await findTsFiles(full)));
    } else if (entry.name.endsWith(".ts") || entry.name.endsWith(".tsx")) {
      results.push(full);
    }
  }
  return results;
}

async function main() {
  const files = await findTsFiles(SRC_DIR);
  const findings = [];

  for (const file of files) {
    const relPath = relative(process.cwd(), file).replace(/\\/g, "/");
    const content = await readFile(file, "utf-8");
    const lines = content.split("\n");

    for (const { regex, kind } of PATTERNS) {
      regex.lastIndex = 0;
      let match;
      while ((match = regex.exec(content)) !== null) {
        const lineNum = content.substring(0, match.index).split("\n").length;
        const line = lines[lineNum - 1].trim();

        if (REVIEWED_FILES.has(relPath)) continue;

        const isSafe = SAFE_PATTERNS.some((p) => p.test(line));
        if (!isSafe) {
          findings.push({ file: relPath, line: lineNum, kind, text: line });
        }
      }
    }
  }

  console.log("\n=== External Origin Trust Gate ===\n");
  console.log(`Files scanned: ${files.length}`);
  console.log(`Unreviewed origin uses: ${findings.length}\n`);

  if (findings.length > 0) {
    for (const f of findings) {
      console.log(`  ✗ ${f.file}:${f.line} [${f.kind}]`);
      console.log(`    ${f.text}\n`);
    }
    console.log(
      "FAIL: Add these to REVIEWED_FILES (with reason) or use publicSiteOrigin instead.",
    );
    process.exit(1);
  }

  console.log("PASS: All request-derived origin uses are reviewed or safe.\n");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
