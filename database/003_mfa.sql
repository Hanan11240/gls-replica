CREATE TABLE IF NOT EXISTS mfa_seeds (
    user_id         UUID PRIMARY KEY REFERENCES users(id),
    encrypted_seed  TEXT NOT NULL,
    last_used_step  BIGINT NOT NULL DEFAULT 0,
    verified        BOOLEAN NOT NULL DEFAULT FALSE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS mfa_recovery_codes (
    id              SERIAL PRIMARY KEY,
    user_id         UUID NOT NULL REFERENCES users(id),
    code_hash       TEXT NOT NULL,
    used            BOOLEAN NOT NULL DEFAULT FALSE,
    used_at         TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_mfa_recovery_user ON mfa_recovery_codes(user_id, used);

INSERT INTO schema_version (version, description)
VALUES (3, 'MFA tables: mfa_seeds, mfa_recovery_codes')
ON CONFLICT DO NOTHING;
