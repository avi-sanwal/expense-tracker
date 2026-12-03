CREATE TABLE merchants (
  id TEXT PRIMARY KEY NOT NULL,
  digest TEXT NOT NULL UNIQUE
);
CREATE TABLE mapping_revisions (
  merchant_id TEXT NOT NULL REFERENCES merchants(id),
  scope TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(typeof(revision) = 'integer' AND revision > 0),
  category_id TEXT NOT NULL,
  state TEXT NOT NULL CHECK(state IN ('pending', 'accepted', 'verified', 'revoked', 'superseded')),
  PRIMARY KEY (merchant_id, scope, revision)
);
CREATE TRIGGER mapping_revisions_no_update BEFORE UPDATE ON mapping_revisions
BEGIN
  SELECT RAISE(ABORT, 'Mapping revisions are immutable');
END;
CREATE TRIGGER mapping_revisions_no_delete BEFORE DELETE ON mapping_revisions
BEGIN
  SELECT RAISE(ABORT, 'Mapping revisions are immutable');
END;
CREATE TABLE current_mappings (
  merchant_id TEXT NOT NULL,
  scope TEXT NOT NULL,
  revision INTEGER NOT NULL,
  PRIMARY KEY (merchant_id, scope),
  FOREIGN KEY (merchant_id, scope, revision) REFERENCES mapping_revisions(merchant_id, scope, revision)
);
CREATE TABLE tallies (
  merchant_id TEXT NOT NULL REFERENCES merchants(id),
  scope TEXT NOT NULL,
  category_id TEXT NOT NULL,
  count INTEGER NOT NULL CHECK(typeof(count) = 'integer' AND count >= 0),
  PRIMARY KEY (merchant_id, scope, category_id)
);
CREATE TABLE receipts (
  request_id TEXT PRIMARY KEY NOT NULL CHECK(length(request_id) BETWEEN 1 AND 128),
  request_hash TEXT NOT NULL CHECK(length(request_hash) BETWEEN 1 AND 128),
  response TEXT NOT NULL CHECK(length(response) <= 4096),
  expires_at INTEGER NOT NULL CHECK(typeof(expires_at) = 'integer' AND expires_at > 0)
);
CREATE TABLE verification_decisions (
  id TEXT PRIMARY KEY NOT NULL,
  merchant_id TEXT NOT NULL,
  scope TEXT NOT NULL,
  revision INTEGER NOT NULL,
  decision TEXT NOT NULL CHECK(decision IN ('verified', 'rejected', 'revoked')),
  FOREIGN KEY (merchant_id, scope, revision) REFERENCES mapping_revisions(merchant_id, scope, revision)
);
