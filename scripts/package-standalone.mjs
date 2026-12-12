#!/usr/bin/env node
/**
 * package-standalone.mjs — Standalone package builder.
 *
 * Creates a deployable archive from the Next.js standalone build.
 * Refuses to include secrets (.env*, .pem, .key) or symlinks outside the build.
 * Outputs: gls-package-<commitSha>.tar.gz with SHA256 checksum.
 */

import { execSync } from "node:child_process";
import { createHash } from "node:crypto";
import { createReadStream, existsSync, lstatSync, readFileSync, writeFileSync } from "node:fs";
import { readdir, cp } from "node:fs/promises";
import { join, resolve } from "node:path";

const FORBIDDEN_PATTERNS = [
  /^\.env/,
  /\.env$/,
  /\.env\./,
  /\.pem$/,
  /\.key$/,
  /\.pfx$/,
  /\.p12$/,
];

async function findForbiddenFiles(dir) {
  const forbidden = [];
  const entries = await readdir(dir, { withFileTypes: true, recursive: true });
  for (const entry of entries) {
    if (FORBIDDEN_PATTERNS.some((p) => p.test(entry.name))) {
      forbidden.push(join(entry.parentPath || dir, entry.name));
    }
    const fullPath = join(entry.parentPath || dir, entry.name);
    if (entry.isSymbolicLink()) {
      const target = resolve(fullPath);
      if (!target.startsWith(resolve(dir))) {
        forbidden.push(`${fullPath} (symlink outside build: ${target})`);
      }
    }
  }
  return forbidden;
}

async function sha256File(filePath) {
  return new Promise((resolve, reject) => {
    const hash = createHash("sha256");
    const stream = createReadStream(filePath);
    stream.on("data", (chunk) => hash.update(chunk));
    stream.on("end", () => resolve(hash.digest("hex")));
    stream.on("error", reject);
  });
}

async function main() {
  const commitSha = process.env.COMMIT_SHA || execSync("git rev-parse HEAD").toString().trim();

  if (!/^[0-9a-f]{40}$/.test(commitSha)) {
    console.error(`Invalid commit SHA: ${commitSha}`);
    process.exit(1);
  }

  const standalonePath = join(process.cwd(), ".next", "standalone");
  if (!existsSync(standalonePath)) {
    console.error("Standalone build not found. Run 'npm run build' first.");
    process.exit(1);
  }

  console.log(`Packaging commit ${commitSha}...\n`);

  // Check for forbidden files.
  const forbidden = await findForbiddenFiles(standalonePath);
  if (forbidden.length > 0) {
    console.error("REFUSED: Forbidden files found in standalone build:");
    forbidden.forEach((f) => console.error(`  ${f}`));
    process.exit(1);
  }

  // Write BUILD-INFO.json.
  const buildInfo = {
    commit: commitSha,
    builtAt: new Date().toISOString(),
    nodeVersion: process.version,
    productionApproved: false,
  };
  writeFileSync(join(standalonePath, "BUILD-INFO.json"), JSON.stringify(buildInfo, null, 2));

  // Copy start-production.mjs and bootstrap files.
  const scriptsTarget = join(standalonePath, "scripts");
  if (!existsSync(scriptsTarget)) {
    execSync(`mkdir -p "${scriptsTarget}"`);
  }
  // azure-admin.mjs runs inside the App Service via infra/azure/create-admin-azure.ps1.
  const scriptsToCopy = ["start-production.mjs", "azure-admin.mjs"];
  for (const script of scriptsToCopy) {
    const src = join(process.cwd(), "scripts", script);
    if (existsSync(src)) {
      await cp(src, join(scriptsTarget, script));
    }
  }

  // Copy static files.
  const staticSrc = join(process.cwd(), ".next", "static");
  const staticDest = join(standalonePath, ".next", "static");
  if (existsSync(staticSrc)) {
    await cp(staticSrc, staticDest, { recursive: true });
  }

  // Copy public files.
  const publicSrc = join(process.cwd(), "public");
  const publicDest = join(standalonePath, "public");
  if (existsSync(publicSrc)) {
    await cp(publicSrc, publicDest, { recursive: true });
  }

  // Create tar.gz archive.
  const archiveName = `gls-package-${commitSha}.tar.gz`;
  execSync(`tar -czf "${archiveName}" -C .next/standalone .`, { stdio: "inherit" });

  // Compute SHA256.
  const sha256 = await sha256File(archiveName);

  console.log(`\nPackage: ${archiveName}`);
  console.log(`SHA256:  ${sha256}`);
  console.log(`Size:    ${lstatSync(archiveName).size} bytes`);

  // Write sha256 to file for CI.
  writeFileSync(`${archiveName}.sha256`, sha256);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
