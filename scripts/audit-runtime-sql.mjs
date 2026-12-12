#!/usr/bin/env node
/**
 * audit-runtime-sql.mjs — Destructive SQL scope gate.
 *
 * Scans src/ for .query() calls containing SQL, detects destructive patterns:
 *   - UPDATE without WHERE → FAIL
 *   - DELETE FROM without WHERE → FAIL
 *   - TRUNCATE or DROP in runtime code → FAIL
 *
 * Scripts in scripts/ and database/ are excluded (they run as admin, not runtime).
 */

import { readdir, readFile } from "node:fs/promises";
import { join, relative } from "node:path";

const SRC_DIR = join(process.cwd(), "src");

const DESTRUCTIVE = [
  { regex: /\bUPDATE\b[^;]*\bSET\b/gi, kind: "UPDATE", requiresWhere: true },
  { regex: /\bDELETE\s+FROM\b/gi, kind: "DELETE FROM", requiresWhere: true },
  { regex: /\bTRUNCATE\b/gi, kind: "TRUNCATE", requiresWhere: false },
  { regex: /\bDROP\s+(TABLE|INDEX|SCHEMA|DATABASE)\b/gi, kind: "DROP", requiresWhere: false },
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

function extractQueryStrings(content) {
  const queries = [];
  const queryRegex = /\.query\s*\(\s*([`"'])/g;
  let match;
  while ((match = queryRegex.exec(content)) !== null) {
    const quote = match[1];
    const start = match.index + match[0].length - 1;
    let end = start + 1;
    let depth = quote === "`" ? 1 : 0;

    if (quote === "`") {
      while (end < content.length) {
        if (content[end] === "`" && content[end - 1] !== "\\") break;
        end++;
      }
    } else {
      while (end < content.length) {
        if (content[end] === quote && content[end - 1] !== "\\") break;
        end++;
      }
    }

    const sql = content.substring(start + 1, end);
    const lineNum = content.substring(0, match.index).split("\n").length;
    queries.push({ sql, line: lineNum });
  }
  return queries;
}

async function main() {
  const files = await findTsFiles(SRC_DIR);
  const failures = [];
  const inventory = [];

  for (const file of files) {
    const relPath = relative(process.cwd(), file).replace(/\\/g, "/");
    const content = await readFile(file, "utf-8");
    const queries = extractQueryStrings(content);

    for (const { sql, line } of queries) {
      for (const { regex, kind, requiresWhere } of DESTRUCTIVE) {
        regex.lastIndex = 0;
        if (regex.test(sql)) {
          const hasWhere = /\bWHERE\b/i.test(sql);
          const entry = { file: relPath, line, kind, hasWhere, sql: sql.substring(0, 120) };
          inventory.push(entry);

          if (requiresWhere && !hasWhere) {
            failures.push({ ...entry, reason: `${kind} without WHERE clause` });
          } else if (!requiresWhere) {
            failures.push({ ...entry, reason: `${kind} not allowed in runtime code` });
          }
        }
      }
    }
  }

  console.log("\n=== Runtime SQL Scope Gate ===\n");
  console.log(`Files scanned: ${files.length}`);
  console.log(`Destructive SQL found: ${inventory.length}`);
  console.log(`Failures: ${failures.length}\n`);

  if (inventory.length > 0) {
    console.log("── Inventory ──");
    for (const e of inventory) {
      const status = failures.some((f) => f.file === e.file && f.line === e.line) ? "✗" : "✓";
      console.log(`  ${status} ${e.file}:${e.line} ${e.kind} WHERE=${e.hasWhere}`);
    }
    console.log();
  }

  if (failures.length > 0) {
    console.log("── FAILURES ──");
    for (const f of failures) {
      console.log(`  ✗ ${f.file}:${f.line} — ${f.reason}`);
      console.log(`    ${f.sql}...\n`);
    }
    console.log("FAIL: Fix the above SQL or move it to a migration/operator script.\n");
    process.exit(1);
  }

  console.log("PASS: All runtime SQL is scoped correctly.\n");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
