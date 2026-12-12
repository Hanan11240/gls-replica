#!/usr/bin/env node
/**
 * hardening/probes/run.cjs — Source-level hardening probes.
 *
 * Tests that security-critical behaviors are correct by reading source code
 * and verifying patterns. Runs with mocked I/O — no network, no database.
 */

"use strict";

const { readFileSync, existsSync } = require("fs");
const { join } = require("path");
const assert = require("assert");

const ROOT = join(__dirname, "..", "..");
let passed = 0;
let failed = 0;

function probe(name, fn) {
  try {
    fn();
    console.log(`  PASS: ${name}`);
    passed++;
  } catch (err) {
    console.log(`  FAIL: ${name}`);
    console.log(`        ${err.message}`);
    failed++;
  }
}

function readSrc(relPath) {
  const full = join(ROOT, "src", relPath);
  if (!existsSync(full)) return null;
  return readFileSync(full, "utf-8");
}

function readScript(relPath) {
  const full = join(ROOT, "scripts", relPath);
  if (!existsSync(full)) return null;
  return readFileSync(full, "utf-8");
}

console.log("\n=== Hardening Probes ===\n");

// ── Auth secret validation ──────────────────────────────────────
probe("Production startup rejects missing AUTH_SECRET", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(src.includes("AUTH_SECRET"), "Must validate AUTH_SECRET");
  assert.ok(src.includes("length < 32") || src.includes(".length < 32"), "Must enforce minimum length");
});

probe("Production startup rejects short AUTH_SECRET", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(/authSecret\.length\s*<\s*32|\.length\s*<\s*32/.test(src), "Must check length >= 32");
});

// ── MFA key separation ──────────────────────────────────────────
probe("MFA key must differ from AUTH_SECRET", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(
    src.includes("mfaKey === authSecret") || src.includes("GLS_MFA_ENCRYPTION_KEY must differ"),
    "Must prevent MFA key = AUTH_SECRET",
  );
});

// ── Mock/demo flags refused ─────────────────────────────────────
probe("Production refuses MOCK_MODE", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(src.includes("MOCK_MODE"), "Must refuse MOCK_MODE");
});

probe("Production refuses ALLOW_BROWSER_DEMO", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(src.includes("ALLOW_BROWSER_DEMO"), "Must refuse ALLOW_BROWSER_DEMO");
});

probe("Production refuses MIGRATION_DATABASE_URL", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(src.includes("MIGRATION_DATABASE_URL"), "Must refuse MIGRATION_DATABASE_URL");
});

// ── Client identity ─────────────────────────────────────────────
probe("GLS_CLIENT_ID must be a valid UUID", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(src.includes("uuidRegex") || src.includes("UUID"), "Must validate UUID format");
});

// ── SITE_URL must be HTTPS ──────────────────────────────────────
probe("SITE_URL must use HTTPS in production", () => {
  const src = readScript("start-production.mjs");
  assert.ok(src, "start-production.mjs not found");
  assert.ok(src.includes("https://"), "Must require HTTPS for SITE_URL");
});

// ── Security headers ────────────────────────────────────────────
probe("Next config sets X-Frame-Options: DENY", () => {
  const src = readFileSync(join(ROOT, "next.config.ts"), "utf-8");
  assert.ok(src.includes("X-Frame-Options") && src.includes("DENY"), "Must set X-Frame-Options: DENY");
});

probe("Next config sets X-Content-Type-Options: nosniff", () => {
  const src = readFileSync(join(ROOT, "next.config.ts"), "utf-8");
  assert.ok(src.includes("nosniff"), "Must set X-Content-Type-Options: nosniff");
});

probe("Next config sets HSTS header", () => {
  const src = readFileSync(join(ROOT, "next.config.ts"), "utf-8");
  assert.ok(src.includes("Strict-Transport-Security"), "Must set HSTS");
});

probe("Next config sets CSP frame-ancestors none", () => {
  const src = readFileSync(join(ROOT, "next.config.ts"), "utf-8");
  assert.ok(src.includes("frame-ancestors 'none'"), "Must set CSP frame-ancestors 'none'");
});

probe("API responses have private no-store cache", () => {
  const src = readFileSync(join(ROOT, "next.config.ts"), "utf-8");
  assert.ok(src.includes("private, no-store"), "API responses must have no-store cache");
});

// ── Vercel disabled ─────────────────────────────────────────────
probe("Vercel deployment is disabled", () => {
  const src = readFileSync(join(ROOT, "vercel.json"), "utf-8");
  const config = JSON.parse(src);
  assert.strictEqual(config.git?.deploymentEnabled, false, "Vercel deployment must be disabled");
});

// ── Standalone output ───────────────────────────────────────────
probe("Next.js output is standalone", () => {
  const src = readFileSync(join(ROOT, "next.config.ts"), "utf-8");
  assert.ok(src.includes('"standalone"') || src.includes("'standalone'"), "output must be standalone");
});

// ── Package refuses secrets ─────────────────────────────────────
probe("Package script refuses .env files", () => {
  const src = readScript("package-standalone.mjs");
  assert.ok(src, "package-standalone.mjs not found");
  assert.ok(src.includes(".env"), "Must check for .env files");
  assert.ok(src.includes("REFUSED") || src.includes("Forbidden"), "Must refuse forbidden files");
});

probe("Package script refuses .pem and .key files", () => {
  const src = readScript("package-standalone.mjs");
  assert.ok(src, "package-standalone.mjs not found");
  assert.ok(src.includes(".pem"), "Must check for .pem");
  assert.ok(src.includes(".key"), "Must check for .key");
});

// ── Health endpoint exists ──────────────────────────────────────
probe("Health check API route exists", () => {
  const path = join(ROOT, "src", "app", "api", "health", "route.ts");
  assert.ok(existsSync(path), "api/health/route.ts must exist");
});

probe("Readiness API route exists", () => {
  const path = join(ROOT, "src", "app", "api", "readiness", "route.ts");
  assert.ok(existsSync(path), "api/readiness/route.ts must exist");
});

// ── Summary ─────────────────────────────────────────────────────
console.log(`\n${passed + failed} probes: ${passed} passed, ${failed} failed.\n`);

if (failed > 0) {
  process.exit(1);
}
