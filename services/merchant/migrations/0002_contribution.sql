ALTER TABLE receipts ADD COLUMN operation_id TEXT;
CREATE INDEX receipts_expiry ON receipts(expires_at, request_id);
ALTER TABLE verification_decisions ADD COLUMN source TEXT NOT NULL DEFAULT 'operator' CHECK(source IN ('operator', 'consensus'));
CREATE TRIGGER tallies_contribution_limit BEFORE UPDATE OF count ON tallies
WHEN NEW.count > 1000000000
BEGIN SELECT RAISE(ABORT, 'Tally limit exceeded'); END;
