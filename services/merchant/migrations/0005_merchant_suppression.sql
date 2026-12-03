CREATE TABLE merchant_suppression_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  merchant_id TEXT NOT NULL REFERENCES merchants(id),
  scope TEXT NOT NULL,
  category_id TEXT NOT NULL,
  action TEXT NOT NULL CHECK(action IN ('suppress', 'release'))
);
CREATE INDEX merchant_suppression_tuple ON merchant_suppression_events(merchant_id, scope, category_id, id DESC);
CREATE TRIGGER merchant_suppression_no_replace BEFORE INSERT ON merchant_suppression_events
WHEN EXISTS (SELECT 1 FROM merchant_suppression_events WHERE id = NEW.id)
BEGIN SELECT RAISE(ABORT, 'Suppression events are immutable'); END;
CREATE TRIGGER merchant_suppression_transition BEFORE INSERT ON merchant_suppression_events
WHEN COALESCE((SELECT action FROM merchant_suppression_events WHERE merchant_id = NEW.merchant_id
  AND scope = NEW.scope AND category_id = NEW.category_id ORDER BY id DESC LIMIT 1), 'release') = NEW.action
BEGIN SELECT RAISE(ABORT, 'Invalid suppression transition'); END;
CREATE TRIGGER merchant_suppression_no_update BEFORE UPDATE ON merchant_suppression_events
BEGIN SELECT RAISE(ABORT, 'Suppression events are immutable'); END;
CREATE TRIGGER merchant_suppression_no_delete BEFORE DELETE ON merchant_suppression_events
BEGIN SELECT RAISE(ABORT, 'Suppression events are immutable'); END;
CREATE VIEW current_merchant_suppressions AS
SELECT e.merchant_id, e.scope, e.category_id FROM merchant_suppression_events e
WHERE e.action = 'suppress' AND e.id = (SELECT max(latest.id) FROM merchant_suppression_events latest
  WHERE latest.merchant_id = e.merchant_id AND latest.scope = e.scope AND latest.category_id = e.category_id);
