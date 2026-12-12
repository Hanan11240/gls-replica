-- 006_runtime_role.sql
-- Restricted runtime role: NO superuser, createdb, createrole, replication.
-- This script is meant to be run by the migration/admin user, NOT the runtime role itself.
-- Variables: RUNTIME_ROLE and RUNTIME_PASSWORD must be substituted before execution.

-- Create the restricted runtime role.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'runtime_role') THEN
    EXECUTE format(
      'CREATE ROLE %I LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION',
      :'runtime_role', :'runtime_password'
    );
  END IF;
END $$;

-- Grant usage on public schema.
GRANT USAGE ON SCHEMA public TO :runtime_role;

-- Full DML on user-facing tables.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  users,
  login_attempts,
  admin_mfa,
  notes,
  files
TO :runtime_role;

-- Append-only on audit tables (no UPDATE or DELETE).
GRANT SELECT, INSERT ON TABLE session_audit TO :runtime_role;

-- Read-only on immutable/ledger tables.
GRANT SELECT ON TABLE client_binding TO :runtime_role;
GRANT SELECT ON TABLE schema_migrations TO :runtime_role;

-- Sequences needed for serial columns.
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO :runtime_role;

-- Explicitly revoke dangerous permissions.
REVOKE TRUNCATE ON ALL TABLES IN SCHEMA public FROM :runtime_role;
REVOKE REFERENCES ON ALL TABLES IN SCHEMA public FROM :runtime_role;
REVOKE TRIGGER ON ALL TABLES IN SCHEMA public FROM :runtime_role;
REVOKE CREATE ON SCHEMA public FROM :runtime_role;
REVOKE ALL ON DATABASE :dbname FROM :runtime_role;

INSERT INTO schema_migrations (version, filename) VALUES (6, '006_runtime_role.sql')
ON CONFLICT (version) DO NOTHING;
