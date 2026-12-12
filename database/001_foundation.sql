CREATE TABLE IF NOT EXISTS client_binding (
    client_id   UUID PRIMARY KEY,
    bound_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS schema_version (
    version     INTEGER PRIMARY KEY,
    applied_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    description TEXT
);

INSERT INTO schema_version (version, description)
VALUES (1, 'Foundation tables: client_binding, schema_version')
ON CONFLICT DO NOTHING;
