import "server-only";
import pg from "pg";

const isProduction = process.env.NODE_ENV === "production";

let _pool: pg.Pool | null = null;

function getPool(): pg.Pool {
  if (_pool) return _pool;

  const pool = new pg.Pool({
    connectionString: process.env.DATABASE_URL,
    max: 5,
    connectionTimeoutMillis: 8000,
    idleTimeoutMillis: 30000,
    statement_timeout: 30000,
    ssl: isProduction ? { rejectUnauthorized: true } : undefined,
  });

  pool.on("error", (err) => {
    console.error("Unexpected pool error:", err.message);
  });

  _pool = pool;
  return pool;
}

export async function query<T extends pg.QueryResultRow = pg.QueryResultRow>(
  text: string,
  params?: unknown[],
): Promise<pg.QueryResult<T>> {
  const pool = getPool();
  return pool.query<T>(text, params);
}

export async function getClient(): Promise<pg.PoolClient> {
  const pool = getPool();
  return pool.connect();
}

export async function checkConnection(): Promise<boolean> {
  try {
    const result = await query("SELECT 1 AS ok");
    return result.rows[0]?.ok === 1;
  } catch {
    return false;
  }
}

export async function currentDatabaseName(): Promise<string> {
  const result = await query<{ current_database: string }>(
    "SELECT current_database()",
  );
  return result.rows[0].current_database;
}

export async function currentRoleName(): Promise<string> {
  const result = await query<{ current_user: string }>(
    "SELECT current_user",
  );
  return result.rows[0].current_user;
}
