CREATE TABLE merchant_registry_metadata (
  merchant_id TEXT PRIMARY KEY NOT NULL REFERENCES merchants(id),
  registry_version INTEGER NOT NULL CHECK(registry_version = 1),
  category_mode TEXT NOT NULL CHECK(category_mode IN ('single', 'multi'))
);
CREATE TABLE merchant_registry_aliases (
  normalized_name TEXT PRIMARY KEY NOT NULL,
  merchant_id TEXT NOT NULL REFERENCES merchants(id),
  name TEXT NOT NULL,
  provenance TEXT NOT NULL
);
CREATE TRIGGER merchant_identity_no_drift BEFORE INSERT ON merchants
WHEN EXISTS (SELECT 1 FROM merchants WHERE (id = NEW.id AND digest <> NEW.digest)
  OR (digest = NEW.digest AND id <> NEW.id))
BEGIN SELECT RAISE(ABORT, 'Merchant identity conflict'); END;
CREATE TRIGGER merchant_identity_no_update BEFORE UPDATE OF id, digest ON merchants
WHEN OLD.id <> NEW.id OR OLD.digest <> NEW.digest
BEGIN SELECT RAISE(ABORT, 'Merchant identity conflict'); END;
CREATE TRIGGER merchant_identity_no_delete BEFORE DELETE ON merchants
BEGIN SELECT RAISE(ABORT, 'Merchant identity cannot be deleted'); END;
CREATE TRIGGER merchant_registry_metadata_no_drift BEFORE INSERT ON merchant_registry_metadata
WHEN EXISTS (SELECT 1 FROM merchant_registry_metadata WHERE merchant_id = NEW.merchant_id
  AND (registry_version <> NEW.registry_version OR category_mode <> NEW.category_mode))
BEGIN SELECT RAISE(ABORT, 'Registry metadata conflict'); END;
CREATE TRIGGER merchant_registry_alias_no_drift BEFORE INSERT ON merchant_registry_aliases
WHEN EXISTS (SELECT 1 FROM merchant_registry_aliases WHERE normalized_name = NEW.normalized_name
  AND (merchant_id <> NEW.merchant_id OR name <> NEW.name OR provenance <> NEW.provenance))
BEGIN SELECT RAISE(ABORT, 'Registry alias conflict'); END;
