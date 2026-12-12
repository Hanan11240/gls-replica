CREATE TABLE IF NOT EXISTS notes (
    id              UUID PRIMARY KEY,
    user_id         UUID NOT NULL REFERENCES users(id),
    title           TEXT NOT NULL,
    content         TEXT NOT NULL DEFAULT '',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at      TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_notes_user ON notes(user_id, deleted_at);

INSERT INTO schema_version (version, description)
VALUES (4, 'Notes table')
ON CONFLICT DO NOTHING;
