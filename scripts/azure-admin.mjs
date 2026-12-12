// One-off: creates the first administrator in this deployment's own database, from inside its App Service.
// Run only through infra/azure/create-admin-azure.ps1, on a freshly migrated database with no accounts.
// Same approach as gls-o: the operator login (migration-database-url) is read from Key Vault with the App Service's
// managed identity, which has temporary access for this run only. The administrator gets a random password that is
// never shown or stored anywhere: they set their own with "Forgot password", then set up MFA.
// Never promotes an existing account, resets a password or deletes records. There is no HTTP route for this.
import { randomBytes, randomUUID } from "node:crypto";
import pg from "pg";
import bcrypt from "bcryptjs";

const BCRYPT_COST = 12; // Same cost as src/lib/auth/password.ts.
const BOOTSTRAP_LOCK = [174983, 24702]; // Advisory lock so two setups can't race.
const REQUIRED_SCHEMA_VERSIONS = [1, 2, 3]; // foundation, auth, mfa

class BootstrapRefused extends Error {
  constructor(message) { super(message); this.name = "BootstrapRefused"; }
}

function validateAdministrator({ email, name }) {
  const e = String(email ?? "").trim().toLowerCase();
  const n = String(name ?? "").trim();
  if (e.length > 254 || !/^[a-z0-9.!#$%&*+\/=?^_`{|}~-]+@[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\.[a-z]{2,63}$/.test(e) || e.includes(".."))
    throw new BootstrapRefused("Enter a valid administrator login email.");
  if (!n || Array.from(n).length > 100 || /[\x00-\x1f\x7f]/.test(n))
    throw new BootstrapRefused("Enter an administrator name of 1 to 100 characters.");
  return { email: e, name: n };
}

function validateTarget(raw) {
  let url;
  try { url = new URL(raw); } catch { throw new BootstrapRefused("Invalid operator database address."); }
  if (!["postgres:", "postgresql:"].includes(url.protocol) || !url.hostname || !url.username || url.pathname.length < 2)
    throw new BootstrapRefused("A PostgreSQL operator connection with an explicit database is required.");
  if (url.searchParams.get("sslmode") !== "verify-full")
    throw new BootstrapRefused("The operator connection must use sslmode=verify-full.");
  return { host: url.hostname, database: decodeURIComponent(url.pathname.slice(1)) };
}

async function managedIdentityToken(endpoint, header) {
  const u = new URL(endpoint);
  u.searchParams.set("resource", "https://vault.azure.net");
  u.searchParams.set("api-version", "2019-08-01");
  const res = await fetch(u, { headers: { "X-IDENTITY-HEADER": header } });
  if (!res.ok) throw new BootstrapRefused(`Managed identity token request failed (${res.status}).`);
  const body = await res.json();
  if (!body?.access_token) throw new BootstrapRefused("Managed identity returned no token.");
  return body.access_token;
}

async function readKeyVaultSecret(vaultUri, name, token) {
  const u = new URL(`secrets/${name}`, vaultUri.endsWith("/") ? vaultUri : `${vaultUri}/`);
  u.searchParams.set("api-version", "7.4");
  const res = await fetch(u, { headers: { Authorization: `Bearer ${token}` } });
  // 403 right after the role grant usually means RBAC hasn't propagated yet; the wrapper retries on this message.
  if (!res.ok) throw new BootstrapRefused(`Key Vault refused the operator login (${res.status}).`);
  const body = await res.json();
  if (typeof body?.value !== "string" || !body.value) throw new BootstrapRefused("Key Vault returned an empty operator login.");
  return body.value;
}

async function bootstrapAdministrator(client, admin) {
  let transaction = false;
  try {
    await client.query("BEGIN"); transaction = true;
    await client.query("SET LOCAL search_path = pg_catalog, public");
    await client.query("SET LOCAL lock_timeout = '5s'");
    await client.query("SET LOCAL statement_timeout = '15s'");
    // Does NOT bypass RLS: it makes filtered reads an error instead of a misleading "empty" table.
    await client.query("SET LOCAL row_security = off");
    const lock = await client.query("SELECT pg_try_advisory_xact_lock($1, $2) AS locked", BOOTSTRAP_LOCK);
    if (lock.rows[0]?.locked !== true) throw new BootstrapRefused("Another administrator setup is running.");

    const tables = await client.query(
      "SELECT to_regclass('public.schema_version') AS sv, to_regclass('public.users') AS u, to_regclass('public.sessions_log') AS sl",
    );
    if (!tables.rows[0]?.sv || !tables.rows[0]?.u || !tables.rows[0]?.sl)
      throw new BootstrapRefused("Database schema is missing. Run the database migrations first.");
    const versions = await client.query("SELECT version FROM public.schema_version");
    const have = new Set(versions.rows.map((r) => Number(r.version)));
    if (REQUIRED_SCHEMA_VERSIONS.some((v) => !have.has(v)))
      throw new BootstrapRefused("Database schema is incomplete. Run the database migrations first.");

    // Block signups between the emptiness check and the insert.
    await client.query("LOCK TABLE public.users, public.sessions_log IN SHARE ROW EXCLUSIVE MODE");
    const existing = await client.query(
      "SELECT EXISTS (SELECT 1 FROM public.users) AS has_users, EXISTS (SELECT 1 FROM public.sessions_log) AS has_audit",
    );
    if (existing.rows[0]?.has_users !== false || existing.rows[0]?.has_audit !== false)
      throw new BootstrapRefused("First-admin setup requires empty accounts and session history. No existing account will be promoted or reset.");

    // 40 random characters: never shown, replaced through "Forgot password".
    const hash = await bcrypt.hash(randomBytes(32).toString("base64url").slice(0, 40), BCRYPT_COST);
    if (!/^\$2[aby]\$12\$[./A-Za-z0-9]{53}$/.test(hash)) throw new BootstrapRefused("Password hashing failed.");

    const id = randomUUID();
    await client.query(
      `INSERT INTO public.users (id, name, email, password_hash, role, active, session_version, mfa_enabled, created_at, updated_at)
       VALUES ($1, $2, $3, $4, 'admin', TRUE, 1, FALSE, NOW(), NOW())`,
      [id, admin.name, admin.email, hash],
    );
    await client.query(
      "INSERT INTO public.sessions_log (user_id, action, ip_address) VALUES ($1, 'bootstrap_admin', NULL)",
      [id],
    );
    await client.query("COMMIT"); transaction = false;
    return { id };
  } catch (error) {
    if (transaction) await client.query("ROLLBACK").catch(() => {});
    throw error;
  }
}

let client;
try {
  if (process.argv.length !== 2) throw new BootstrapRefused("Azure first-admin setup accepts no command-line arguments.");
  const env = process.env;
  if (env.NODE_ENV !== "production" || env.GLS_ALLOW_AZURE_ADMIN !== "true")
    throw new BootstrapRefused("Explicit Azure first-admin approval is required.");
  if (!env.DATABASE_NAME || !env.GLS_KEY_VAULT_URI || !env.IDENTITY_ENDPOINT || !env.IDENTITY_HEADER)
    throw new BootstrapRefused("This isn't a deployed App Service with a managed identity.");
  const admin = validateAdministrator({ email: env.GLS_ADMIN_EMAIL, name: env.GLS_ADMIN_NAME });

  const token = await managedIdentityToken(env.IDENTITY_ENDPOINT, env.IDENTITY_HEADER);
  const operatorUrl = await readKeyVaultSecret(env.GLS_KEY_VAULT_URI, "migration-database-url", token);
  const where = validateTarget(operatorUrl);
  if (where.database !== env.DATABASE_NAME)
    throw new BootstrapRefused("The operator login is not for this deployment's database.");

  client = new pg.Client({ connectionString: operatorUrl, connectionTimeoutMillis: 10000 });
  await client.connect();
  const result = await bootstrapAdministrator(client, admin);
  console.log(`Created first administrator ${result.id} (${admin.email}). Their password is random and unknown: set it with "Forgot password", then set up MFA.`);
} catch (error) {
  // Never print raw database errors: they can contain connection details.
  console.error(
    error instanceof BootstrapRefused
      ? error.message
      : `Administrator setup failed. ${error?.code ?? ""} ${String(error?.message ?? "").replace(/postgres(?:ql)?:\/\/\S+/gi, "[redacted]").slice(0, 160)}`,
  );
  process.exitCode = 1;
} finally {
  if (client) await client.end().catch(() => {});
  console.log(`AZURE-ADMIN-END ${process.exitCode ? "failed" : "ok"}`);
}
