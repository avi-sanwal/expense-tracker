type Tuple = { merchantId: string; scope: string; categoryId: string };
type Action = 'suppress' | 'release';

function validate(tuple: Tuple): void {
  if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(tuple.merchantId) || tuple.merchantId.length > 128 ||
      tuple.scope !== tuple.merchantId ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(tuple.categoryId)) {
    throw new Error('Invalid suppression request');
  }
}

export async function setSuppression(db: D1Database, tuple: Tuple, action: Action): Promise<void> {
  validate(tuple);
  if (action !== 'suppress' && action !== 'release') throw new Error('Invalid suppression request');
  await db.prepare('INSERT INTO merchant_suppression_events (merchant_id, scope, category_id, action) VALUES (?, ?, ?, ?)')
    .bind(tuple.merchantId, tuple.scope, tuple.categoryId, action).run();
}

export async function isSuppressed(db: D1Database, tuple: Tuple): Promise<boolean> {
  validate(tuple);
  const row = await db.prepare('SELECT 1 AS found FROM current_merchant_suppressions WHERE merchant_id = ? AND scope = ? AND category_id = ?')
    .bind(tuple.merchantId, tuple.scope, tuple.categoryId).first();
  return row !== null;
}
