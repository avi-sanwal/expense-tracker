import { validatePublicRegistry } from './registry';

export async function syncPublicRegistry(db: D1Database, input: unknown): Promise<void> {
  const registry = await validatePublicRegistry(input);
  const statementCount = registry.merchants.reduce((sum, merchant) => sum + 2 + merchant.aliases.length, 0);
  if (statementCount > 100) throw new Error('Registry batch is too large');
  const statements: D1PreparedStatement[] = [];
  for (const merchant of registry.merchants) {
    statements.push(db.prepare('INSERT INTO merchants (id, digest) VALUES (?, ?) ON CONFLICT DO NOTHING')
      .bind(merchant.id, merchant.digest));
    statements.push(db.prepare('INSERT INTO merchant_registry_metadata (merchant_id, registry_version, category_mode) VALUES (?, ?, ?) ON CONFLICT DO NOTHING')
      .bind(merchant.id, registry.version, merchant.categoryMode));
    for (const alias of merchant.aliases) {
      statements.push(db.prepare('INSERT INTO merchant_registry_aliases (normalized_name, merchant_id, name, provenance) VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING')
        .bind(alias.normalizedKey, merchant.id, alias.name, alias.provenance));
    }
  }
  if (statements.length > 0) await db.batch(statements);
}
