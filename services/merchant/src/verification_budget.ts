type BudgetLimits = { global: number; merchant: number };

export async function reserveVerification(db: Pick<D1Database, 'prepare'>, digest: string, limits: BudgetLimits): Promise<boolean> {
  if (!/^[0-9a-f]{64}$/.test(digest) || !Number.isSafeInteger(limits.global) || !Number.isSafeInteger(limits.merchant) ||
      limits.global < 1 || limits.merchant < 1 || limits.global > 1000000000 || limits.merchant > 1000000000) {
    throw new Error('Invalid verification budget');
  }
  const result = await db.prepare(`WITH eligible AS MATERIALIZED (
    SELECT m.id, CAST(unixepoch() / 86400 AS INTEGER) AS today
    FROM merchants m
    LEFT JOIN verification_budget g ON g.key = 'global'
    LEFT JOIN verification_budget b ON b.key = 'merchant:' || m.id
    WHERE m.digest = ?
      AND (g.day IS NULL OR g.day <= CAST(unixepoch() / 86400 AS INTEGER))
      AND (b.day IS NULL OR b.day <= CAST(unixepoch() / 86400 AS INTEGER))
      AND (g.day IS NULL OR g.day < CAST(unixepoch() / 86400 AS INTEGER) OR g.count < ?)
      AND (b.day IS NULL OR b.day < CAST(unixepoch() / 86400 AS INTEGER) OR b.count < ?)
  ), candidates AS (
    SELECT 'global' AS key, today FROM eligible
    UNION ALL SELECT 'merchant:' || id, today FROM eligible
  )
  INSERT INTO verification_budget (key, day, count)
    SELECT key, today, 1 FROM candidates WHERE 1
    ON CONFLICT(key) DO UPDATE SET
      count = CASE WHEN verification_budget.day = excluded.day THEN verification_budget.count + 1 ELSE 1 END,
      day = excluded.day
    RETURNING key`).bind(digest, limits.global, limits.merchant).all<{key: string}>();
  if (result.results.length === 0) return false;
  if (result.results.length !== 2) throw new Error('Verification budget reservation failed');
  return true;
}
