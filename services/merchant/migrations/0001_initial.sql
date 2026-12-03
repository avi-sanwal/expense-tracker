CREATE TABLE merchants (
  id TEXT PRIMARY KEY NOT NULL,
  digest TEXT NOT NULL UNIQUE
);
CREATE TABLE mapping_revisions (
  merchant_id TEXT NOT NULL REFERENCES merchants(id),
  scope TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(typeof(revision) = 'integer' AND revision > 0),
  category_id TEXT NOT NULL,
  state TEXT NOT NULL CHECK(state IN ('pending', 'accepted', 'verified')),
  policy_version TEXT,
  tally_snapshot TEXT,
  candidate_revision INTEGER,
  evidence_reference TEXT,
  PRIMARY KEY (merchant_id, scope, revision),
  UNIQUE (merchant_id, scope, revision, category_id),
  FOREIGN KEY (merchant_id, scope, candidate_revision, category_id)
    REFERENCES mapping_revisions(merchant_id, scope, revision, category_id),
  CHECK(state <> 'accepted' OR (policy_version IS NOT NULL AND length(trim(policy_version)) > 0
    AND tally_snapshot IS NOT NULL AND CASE WHEN json_valid(tally_snapshot) THEN json_type(tally_snapshot) = 'object' ELSE 0 END)),
  CHECK(state <> 'verified' OR (candidate_revision IS NOT NULL AND candidate_revision < revision
    AND evidence_reference IS NOT NULL AND length(trim(evidence_reference)) > 0))
);
CREATE TRIGGER mapping_revisions_evidence BEFORE INSERT ON mapping_revisions
WHEN (NEW.state = 'accepted' AND (EXISTS (
  SELECT 1 FROM json_each(NEW.tally_snapshot) WHERE type <> 'integer' OR value < 0 OR length(key) = 0
) OR NOT EXISTS (SELECT 1 FROM json_each(NEW.tally_snapshot)
  WHERE key = NEW.category_id AND type = 'integer' AND value > 0))) OR (NEW.state = 'verified' AND NOT EXISTS (
  SELECT 1 FROM mapping_revisions candidate
  WHERE candidate.merchant_id = NEW.merchant_id AND candidate.scope = NEW.scope
    AND candidate.revision = NEW.candidate_revision AND candidate.category_id = NEW.category_id
    AND NOT EXISTS (SELECT 1 FROM verification_decisions d
      WHERE d.merchant_id = candidate.merchant_id AND d.scope = candidate.scope
        AND d.revision = candidate.revision AND d.decision IN ('rejected', 'revoked'))
    AND ((candidate.state = 'accepted' AND EXISTS (
      SELECT 1 FROM current_mappings c WHERE c.merchant_id = candidate.merchant_id
        AND c.scope = candidate.scope AND c.revision = candidate.revision
    )) OR (candidate.state = 'pending' AND NOT EXISTS (
      SELECT 1 FROM mapping_revisions newer WHERE newer.merchant_id = candidate.merchant_id
        AND newer.scope = candidate.scope AND newer.revision > candidate.revision
    )))
))
BEGIN
  SELECT RAISE(ABORT, 'Invalid mapping evidence');
END;
CREATE TRIGGER mapping_revisions_no_update BEFORE UPDATE ON mapping_revisions
BEGIN
  SELECT RAISE(ABORT, 'Mapping revisions are immutable');
END;
CREATE TRIGGER mapping_revisions_no_replace BEFORE INSERT ON mapping_revisions
WHEN EXISTS (
  SELECT 1 FROM mapping_revisions
  WHERE merchant_id = NEW.merchant_id AND scope = NEW.scope AND revision = NEW.revision
)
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
CREATE INDEX verification_decisions_target ON verification_decisions(merchant_id, scope, revision, decision);
CREATE VIEW eligible_mapping_revisions AS
  SELECT r.merchant_id, r.scope, r.revision FROM mapping_revisions r
  WHERE r.state IN ('accepted', 'verified') AND NOT EXISTS (
    SELECT 1 FROM verification_decisions d WHERE d.merchant_id = r.merchant_id
      AND d.scope = r.scope AND d.revision = r.revision AND d.decision IN ('rejected', 'revoked')
  );
CREATE VIEW promotable_mapping_revisions AS
  SELECT e.merchant_id, e.scope, e.revision FROM eligible_mapping_revisions e
  WHERE NOT EXISTS (SELECT 1 FROM mapping_revisions newer WHERE newer.merchant_id = e.merchant_id
    AND newer.scope = e.scope AND newer.revision > e.revision);
CREATE TRIGGER current_mappings_eligible_insert BEFORE INSERT ON current_mappings
WHEN NOT EXISTS (SELECT 1 FROM current_mappings WHERE merchant_id = NEW.merchant_id AND scope = NEW.scope AND revision = NEW.revision)
 AND (NOT EXISTS (SELECT 1 FROM promotable_mapping_revisions WHERE merchant_id = NEW.merchant_id AND scope = NEW.scope AND revision = NEW.revision)
 OR EXISTS (SELECT 1 FROM current_mappings c JOIN mapping_revisions old ON old.merchant_id = c.merchant_id AND old.scope = c.scope AND old.revision = c.revision
   JOIN mapping_revisions target ON target.merchant_id = NEW.merchant_id AND target.scope = NEW.scope AND target.revision = NEW.revision
   WHERE c.merchant_id = NEW.merchant_id AND c.scope = NEW.scope AND old.state = 'verified' AND target.state = 'accepted'))
BEGIN SELECT RAISE(ABORT, 'Mapping revision is not eligible'); END;
CREATE TRIGGER current_mappings_eligible_update BEFORE UPDATE ON current_mappings
WHEN NEW.merchant_id <> OLD.merchant_id OR NEW.scope <> OLD.scope OR (NEW.revision <> OLD.revision AND
 (NOT EXISTS (SELECT 1 FROM promotable_mapping_revisions WHERE merchant_id = NEW.merchant_id AND scope = NEW.scope AND revision = NEW.revision)
 OR EXISTS (SELECT 1 FROM mapping_revisions previous JOIN mapping_revisions target
   ON target.merchant_id = NEW.merchant_id AND target.scope = NEW.scope AND target.revision = NEW.revision
   WHERE previous.merchant_id = OLD.merchant_id AND previous.scope = OLD.scope AND previous.revision = OLD.revision
     AND previous.state = 'verified' AND target.state = 'accepted')))
BEGIN SELECT RAISE(ABORT, 'Mapping revision is not eligible'); END;
CREATE TRIGGER current_mappings_audited_delete BEFORE DELETE ON current_mappings
WHEN NOT EXISTS (SELECT 1 FROM verification_decisions d WHERE d.merchant_id = OLD.merchant_id
  AND d.scope = OLD.scope AND d.revision = OLD.revision AND d.decision IN ('rejected', 'revoked'))
BEGIN SELECT RAISE(ABORT, 'Mapping removal requires a decision'); END;
CREATE TRIGGER verification_decisions_invalidate AFTER INSERT ON verification_decisions
WHEN NEW.decision IN ('rejected', 'revoked')
BEGIN
  DELETE FROM current_mappings WHERE merchant_id = NEW.merchant_id AND scope = NEW.scope AND revision = NEW.revision;
END;
CREATE TRIGGER verification_decisions_no_update BEFORE UPDATE ON verification_decisions
BEGIN SELECT RAISE(ABORT, 'Verification decisions are immutable'); END;
CREATE TRIGGER verification_decisions_no_delete BEFORE DELETE ON verification_decisions
BEGIN SELECT RAISE(ABORT, 'Verification decisions are immutable'); END;
CREATE TRIGGER verification_decisions_no_replace BEFORE INSERT ON verification_decisions
WHEN EXISTS (SELECT 1 FROM verification_decisions WHERE id = NEW.id)
BEGIN SELECT RAISE(ABORT, 'Verification decisions are immutable'); END;
