CREATE TABLE IF NOT EXISTS files (
    id              UUID PRIMARY KEY,
    user_id         UUID NOT NULL REFERENCES users(id),
    file_name       TEXT NOT NULL,
    blob_path       TEXT NOT NULL,
    content_type    TEXT NOT NULL,
    size_bytes      BIGINT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at      TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_files_user ON files(user_id, deleted_at);

INSERT INTO schema_version (version, description)
VALUES (5, 'Files table for Azure Blob Storage metadata')
ON CONFLICT DO NOTHING;
