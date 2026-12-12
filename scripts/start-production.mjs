#!/usr/bin/env node
/**
 * start-production.mjs — Production startup validator.
 *
 * Validates ALL required environment variables before starting the Next.js
 * standalone server. Refuses mock/demo flags in production.
 *
 * Usage: node scripts/start-production.mjs --standalone
 */

import { execSync } from "node:child_process";
import { existsSync } from "node:fs";
import { join } from "node:path";

const isStandalone = process.argv.includes("--standalone");

function fail(message) {
  console.error(`STARTUP REFUSED: ${message}`);
  process.exit(1);
}

function requireEnv(name, description) {
  const value = process.env[name];
  if (!value || value.trim() === "") {
    fail(`Missing required env var: ${name} (${description})`);
  }
  return value.trim();
}

function refuseEnv(name, reason) {
  if (process.env[name] && process.env[name].trim() !== "") {
    fail(`Env var ${name} must NOT be set in production: ${reason}`);
  }
}

function validateConfig() {
  console.log("Validating production configuration...\n");

  const isProduction = process.env.NODE_ENV === "production";
  if (!isProduction) {
    fail("NODE_ENV must be 'production'");
  }

  // Required secrets.
  const authSecret = requireEnv("AUTH_SECRET", "Session signing secret");
  if (authSecret.length < 32) {
    fail("AUTH_SECRET must be at least 32 characters");
  }

  const mfaKey = requireEnv("GLS_MFA_ENCRYPTION_KEY", "MFA encryption key (32 bytes base64)");
  if (mfaKey === authSecret) {
    fail("GLS_MFA_ENCRYPTION_KEY must differ from AUTH_SECRET");
  }

  // Client identity.
  const clientId = requireEnv("GLS_CLIENT_ID", "Client UUID");
  const uuidRegex = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  if (!uuidRegex.test(clientId)) {
    fail("GLS_CLIENT_ID must be a valid UUID");
  }

  requireEnv("GLS_DATABASE_NAME", "Database name");
  requireEnv("GLS_DATABASE_ROLE", "Database runtime role");

  // Database.
  const dbUrl = requireEnv("DATABASE_URL", "PostgreSQL connection string");
  if (!dbUrl.startsWith("postgresql://") && !dbUrl.startsWith("postgres://")) {
    fail("DATABASE_URL must be a PostgreSQL connection string");
  }

  // Site URL.
  const siteUrl = requireEnv("SITE_URL", "Public site URL");
  if (!siteUrl.startsWith("https://")) {
    fail("SITE_URL must use HTTPS in production");
  }
  if (siteUrl.includes("?") || siteUrl.endsWith("/")) {
    fail("SITE_URL must not include query string or trailing slash");
  }

  // Legal.
  requireEnv("PRIVACY_POLICY_URL", "Privacy policy URL");
  requireEnv("TERMS_URL", "Terms URL");
  requireEnv("PRIVACY_POLICY_VERSION", "Privacy policy version");
  requireEnv("TERMS_POLICY_VERSION", "Terms policy version");

  // Refuse mock/demo flags.
  refuseEnv("MOCK_MODE", "Mock mode not allowed in production");
  refuseEnv("ALLOW_BROWSER_DEMO", "Browser demo not allowed in production");
  refuseEnv("MIGRATION_DATABASE_URL", "Migration credentials must not be in app settings");
  refuseEnv("GLS_ALLOW_SCHEMA_MIGRATION", "Schema migration flag not allowed in production");
  refuseEnv("ADMIN_EMAILS", "Legacy admin emails not allowed in production");

  console.log("  AUTH_SECRET:            OK (length >= 32)");
  console.log("  GLS_MFA_ENCRYPTION_KEY: OK (differs from AUTH_SECRET)");
  console.log("  GLS_CLIENT_ID:          OK (valid UUID)");
  console.log("  DATABASE_URL:           OK (PostgreSQL)");
  console.log("  SITE_URL:               OK (HTTPS)");
  console.log("  Legal URLs:             OK");
  console.log("  Mock/demo flags:        OK (all absent)");
  console.log("\nConfiguration valid.\n");
}

function startServer() {
  if (isStandalone) {
    const serverPath = join(process.cwd(), ".next", "standalone", "server.js");
    if (!existsSync(serverPath)) {
      fail(`Standalone server not found at ${serverPath}`);
    }
    console.log("Starting standalone server...");
    // Import and run the standalone server.
    import(serverPath);
  } else {
    console.log("Starting Next.js server...");
    execSync("npx next start", { stdio: "inherit" });
  }
}

try {
  validateConfig();
  startServer();
} catch (err) {
  if (err.message?.startsWith("STARTUP REFUSED")) throw err;
  console.error("Startup error:", err.message);
  process.exit(1);
}
