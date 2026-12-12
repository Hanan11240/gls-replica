#!/usr/bin/env node
/**
 * check-module-boundaries.mjs — Module boundary enforcement.
 *
 * Prevents cross-module imports that would couple orthogonal concerns.
 * Each module under src/lib/ is treated as a boundary.
 *
 * Rules:
 *   - lib/auth cannot import from lib/storage
 *   - lib/storage cannot import from lib/auth
 *   - lib/db is a shared foundation (anyone can import)
 *   - lib/security is a shared foundation (anyone can import)
 *   - Components and app routes can import from any lib module.
 *
 * Fails CI on violations.
 */

import { readdir, readFile } from "node:fs/promises";
import { join, relative } from "node:path";

const SRC_DIR = join(process.cwd(), "src");

const BOUNDARIES = [
  { module: "lib/auth", forbidden: ["lib/storage"] },
  { module: "lib/storage", forbidden: ["lib/auth"] },
];

const IMPORT_PATTERN = /(?:import|from)\s+["']@\/([^"']+)["']/g;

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
  const violations = [];

  for (const { module: mod, forbidden } of BOUNDARIES) {
    const modDir = join(SRC_DIR, mod);
    const files = await findTsFiles(modDir);

    for (const file of files) {
      const relPath = relative(process.cwd(), file).replace(/\\/g, "/");
      const content = await readFile(file, "utf-8");
      const lines = content.split("\n");

      for (let i = 0; i < lines.length; i++) {
        const line = lines[i];
        IMPORT_PATTERN.lastIndex = 0;
        let match;
        while ((match = IMPORT_PATTERN.exec(line)) !== null) {
          const importPath = match[1];
          for (const f of forbidden) {
            if (importPath.startsWith(f + "/") || importPath === f) {
              violations.push({
                file: relPath,
                line: i + 1,
                from: mod,
                to: f,
                importPath,
              });
            }
          }
        }
      }
    }
  }

  console.log("\n=== Module Boundary Check ===\n");
  console.log("Boundaries enforced:");
  for (const { module: mod, forbidden } of BOUNDARIES) {
    console.log(`  ${mod} cannot import from: ${forbidden.join(", ")}`);
  }
  console.log(`\nViolations: ${violations.length}\n`);

  if (violations.length > 0) {
    for (const v of violations) {
      console.log(`  ✗ ${v.file}:${v.line}`);
      console.log(`    ${v.from} → ${v.to} (import "${v.importPath}")\n`);
    }
    console.log("FAIL: Fix the above boundary violations.\n");
    process.exit(1);
  }

  console.log("PASS: No module boundary violations found.\n");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
