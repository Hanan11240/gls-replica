#!/usr/bin/env node
/**
 * audit-sensitive-logging.mjs — Sensitive logging gate.
 *
 * Scans src/ for console.log/warn/error/info/debug calls that reference
 * potentially sensitive data (token, secret, password, key, email, body,
 * cookie, authorization, database, url).
 *
 * Known-safe patterns are classified. Unclassified finds fail CI.
 */

import { readdir, readFile } from "node:fs/promises";
import { join, relative } from "node:path";

const SRC_DIR = join(process.cwd(), "src");

const SENSITIVE_KEYWORDS = [
  "token",
  "secret",
  "password",
  "key",
  "email",
  "body",
  "request",
  "response",
  "cookie",
  "authorization",
  "database",
  "url",
];

const CONSOLE_PATTERN = /console\.(log|warn|error|info|debug)\s*\(/g;

const SAFE_PATTERNS = [
  /console\.error\s*\(\s*["'`].*(?:failed|error|invalid|unable|cannot)/i,
  /console\.warn\s*\(\s*["'`].*(?:deprecated|warning|missing)/i,
  /console\.log\s*\(\s*["'`](?:PASS|FAIL|OK|Running|Checking|Starting)/,
  /console\.error\s*\(\s*["'`][^"'`]*["'`]\s*\)/,
  /console\.log\s*\(\s*["'`][^"'`]*["'`]\s*\)/,
];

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
  const unclassified = [];
  let totalFinds = 0;

  for (const file of files) {
    const relPath = relative(process.cwd(), file).replace(/\\/g, "/");
    const content = await readFile(file, "utf-8");
    const lines = content.split("\n");

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (!CONSOLE_PATTERN.test(line)) continue;
      CONSOLE_PATTERN.lastIndex = 0;

      const lower = line.toLowerCase();
      const hasSensitive = SENSITIVE_KEYWORDS.some((kw) => lower.includes(kw));
      if (!hasSensitive) continue;

      totalFinds++;

      const isSafe = SAFE_PATTERNS.some((p) => p.test(line.trim()));
      if (!isSafe) {
        unclassified.push({ file: relPath, line: i + 1, text: line.trim() });
      }
    }
  }

  console.log("\n=== Sensitive Logging Gate ===\n");
  console.log(`Files scanned: ${files.length}`);
  console.log(`Logging with sensitive keywords: ${totalFinds}`);
  console.log(`Unclassified: ${unclassified.length}\n`);

  if (unclassified.length > 0) {
    for (const f of unclassified) {
      console.log(`  ✗ ${f.file}:${f.line}`);
      console.log(`    ${f.text}\n`);
    }
    console.log("FAIL: Add these to SAFE_PATTERNS (with reason) or remove the sensitive data.\n");
    process.exit(1);
  }

  console.log("PASS: No unclassified sensitive logging found.\n");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
