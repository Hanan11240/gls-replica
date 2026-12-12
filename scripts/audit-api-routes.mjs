#!/usr/bin/env node
/**
 * audit-api-routes.mjs — API route guard inventory.
 *
 * Walks all src/app/api/ route files and classifies each as:
 *   - explicit-public: health, readiness, login, signup, webhooks (with documented reason)
 *   - guarded: contains requireUser, requireAdmin, verifyCronSecret, or similar guard
 *
 * Fails CI if any route is unclassified.
 */

import { readdir, readFile } from "node:fs/promises";
import { join, relative } from "node:path";

const API_DIR = join(process.cwd(), "src", "app", "api");

const EXPLICIT_PUBLIC = {
  "api/health/route.ts": "Health check endpoint — no auth needed",
  "api/readiness/route.ts": "Readiness probe — no auth needed",
  "api/auth/login/route.ts": "Login endpoint — accepts credentials",
  "api/auth/signup/route.ts": "Signup endpoint — creates new accounts",
  "api/auth/logout/route.ts": "Logout endpoint — only clears the caller's own session cookie",
};

const GUARD_PATTERNS = [
  /requireUser\s*\(/,
  /requireAdmin\s*\(/,
  /verifyCronSecret\s*\(/,
  /verifySession\s*\(/,
  /requireOperator\s*\(/,
];

async function findRouteFiles(dir) {
  const results = [];
  let entries;
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch {
    return results;
  }
  for (const entry of entries) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...(await findRouteFiles(full)));
    } else if (entry.name === "route.ts" || entry.name === "route.js") {
      results.push(full);
    }
  }
  return results;
}

async function main() {
  const files = await findRouteFiles(API_DIR);

  if (files.length === 0) {
    console.log("No API route files found — skipping audit.");
    process.exit(0);
  }

  const publicRoutes = [];
  const guardedRoutes = [];
  const unclassified = [];

  for (const file of files) {
    const rel = relative(join(process.cwd(), "src", "app"), file).replace(/\\/g, "/");
    const content = await readFile(file, "utf-8");

    if (EXPLICIT_PUBLIC[rel]) {
      publicRoutes.push({ route: rel, reason: EXPLICIT_PUBLIC[rel] });
      continue;
    }

    const hasGuard = GUARD_PATTERNS.some((p) => p.test(content));
    if (hasGuard) {
      guardedRoutes.push({ route: rel });
    } else {
      unclassified.push({ route: rel });
    }
  }

  console.log("\n=== API Route Guard Inventory ===\n");
  console.log(`Total routes: ${files.length}`);
  console.log(`  Public:       ${publicRoutes.length}`);
  console.log(`  Guarded:      ${guardedRoutes.length}`);
  console.log(`  Unclassified: ${unclassified.length}\n`);

  if (publicRoutes.length > 0) {
    console.log("── Explicit-public ──");
    for (const r of publicRoutes) {
      console.log(`  ✓ ${r.route}  (${r.reason})`);
    }
    console.log();
  }

  if (guardedRoutes.length > 0) {
    console.log("── Guarded ──");
    for (const r of guardedRoutes) {
      console.log(`  ✓ ${r.route}`);
    }
    console.log();
  }

  if (unclassified.length > 0) {
    console.log("── UNCLASSIFIED (FAIL) ──");
    for (const r of unclassified) {
      console.log(`  ✗ ${r.route}`);
    }
    console.log(
      "\nFAIL: Every API route must have an explicit guard or be listed in EXPLICIT_PUBLIC.",
    );
    process.exit(1);
  }

  console.log("PASS: All API routes are classified.\n");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
