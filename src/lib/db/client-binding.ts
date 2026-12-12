import "server-only";
import { query, currentDatabaseName, currentRoleName } from "./pool";
import { getConfig } from "../security/runtime-config";

const KNOWN_TABLES = [
  "client_binding",
  "schema_version",
  "users",
  "login_attempts",
  "mfa_seeds",
  "mfa_recovery_codes",
  "notes",
  "files",
  "sessions_log",
] as const;

interface RolePrivileges {
  rolsuper: boolean;
  rolcreaterole: boolean;
  rolcreatedb: boolean;
  rolreplication: boolean;
  rolbypassrls: boolean;
}

export async function verifyClientBinding(): Promise<void> {
  const config = getConfig();

  const actualDb = await currentDatabaseName();
  if (actualDb !== config.DATABASE_NAME) {
    throw new Error(
      `Database mismatch: expected ${config.DATABASE_NAME}, connected to ${actualDb}`,
    );
  }

  const actualRole = await currentRoleName();
  if (actualRole !== config.DATABASE_ROLE) {
    throw new Error(
      `Role mismatch: expected ${config.DATABASE_ROLE}, connected as ${actualRole}`,
    );
  }

  const privResult = await query<RolePrivileges>(
    `SELECT rolsuper, rolcreaterole, rolcreatedb, rolreplication, rolbypassrls
     FROM pg_roles WHERE rolname = $1`,
    [actualRole],
  );

  if (privResult.rows.length === 0) {
    throw new Error(`Role ${actualRole} not found in pg_roles`);
  }

  const priv = privResult.rows[0];
  if (priv.rolsuper || priv.rolcreaterole || priv.rolcreatedb || priv.rolreplication || priv.rolbypassrls) {
    throw new Error(
      `Runtime role ${actualRole} has dangerous privileges — refusing to start`,
    );
  }

  const bindingResult = await query<{ client_id: string }>(
    "SELECT client_id FROM client_binding LIMIT 1",
  );

  if (bindingResult.rows.length === 0) {
    throw new Error("No client binding found — database not bootstrapped");
  }

  if (bindingResult.rows[0].client_id !== config.CLIENT_ID) {
    throw new Error(
      `Client ID mismatch: env says ${config.CLIENT_ID}, database says ${bindingResult.rows[0].client_id}`,
    );
  }
}

export async function verifySchemaIntegrity(): Promise<boolean> {
  try {
    const result = await query<{ tablename: string }>(
      `SELECT tablename FROM pg_tables WHERE schemaname = 'public'`,
    );

    const actualTables = new Set(result.rows.map((r) => r.tablename));

    for (const expected of KNOWN_TABLES) {
      if (!actualTables.has(expected)) {
        console.error(`Missing expected table: ${expected}`);
        return false;
      }
    }

    return true;
  } catch {
    return false;
  }
}
