-- P2-08 executable design only. TEMP objects in an isolated ledger, never a migration.
-- The session supplies user_id. There is no server-admin or personal-ledger fallback.
CREATE TEMP TABLE space_meta (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  space_id TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('active', 'frozen', 'archived'))
);
CREATE TEMP TABLE space_members (
  user_id TEXT PRIMARY KEY NOT NULL,
  grant_id TEXT UNIQUE NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('owner', 'editor', 'viewer'))
);
CREATE UNIQUE INDEX one_owner ON space_members(role) WHERE role = 'owner';

-- Only current grants live here. A role change or a new membership gets a fresh ID.
CREATE TEMP VIEW space_permissions AS
  WITH allowed(role, action) AS (VALUES
    ('owner', 'read'), ('owner', 'create'), ('owner', 'receipt'), ('owner', 'correct'),
    ('owner', 'manage'), ('owner', 'audit'), ('owner', 'export'),
    ('editor', 'read'), ('editor', 'create'), ('editor', 'receipt'), ('editor', 'leave'),
    ('viewer', 'read'), ('viewer', 'leave')
  )
  SELECT space_id, user_id, grant_id, action
  FROM space_meta CROSS JOIN space_members JOIN allowed USING (role)
  WHERE state = 'active';

-- A pending offer to a particular registered account grants no access by itself.
CREATE TEMP TABLE space_invites (
  id TEXT PRIMARY KEY NOT NULL,
  issuer_grant_id TEXT NOT NULL,
  recipient_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('editor', 'viewer')),
  expires_at INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending', 'accepted', 'revoked', 'declined', 'expired'))
);
CREATE UNIQUE INDEX pending_recipient ON space_invites(recipient_id) WHERE state = 'pending';

-- Minimal projection for testing receipt provenance and atomicity.
CREATE TEMP TABLE space_audit (
  seq INTEGER PRIMARY KEY,
  actor_id TEXT NOT NULL,
  grant_id TEXT NOT NULL,
  event TEXT NOT NULL,
  resource_id TEXT NOT NULL,
  operation_id TEXT UNIQUE
);
