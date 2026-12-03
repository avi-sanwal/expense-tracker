export type VerifiedMerchantMapping = {
  merchantId: string;
  digest: string;
  scope: string;
  categoryId: string;
  revision: number;
};

const digestPattern = /^[0-9a-f]{64}$/;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export async function exportVerifiedMerchantMappings(
  db: D1Database,
  builtInCategoryIds: ReadonlySet<string>,
): Promise<VerifiedMerchantMapping[]> {
  const result = await db.prepare(`
    SELECT m.id AS merchantId, m.digest, c.scope, r.category_id AS categoryId, c.revision
    FROM current_mappings c
    JOIN merchants m ON m.id = c.merchant_id
    JOIN eligible_mapping_revisions e ON e.merchant_id = c.merchant_id
      AND e.scope = c.scope AND e.revision = c.revision
    JOIN mapping_revisions r ON r.merchant_id = c.merchant_id
      AND r.scope = c.scope AND r.revision = c.revision
    WHERE r.state = 'verified'
      AND c.scope = c.merchant_id
      AND NOT EXISTS (
        SELECT 1 FROM current_mappings other
        WHERE other.merchant_id = c.merchant_id AND other.scope <> c.scope
      )
    ORDER BY m.digest, c.scope
  `).all<VerifiedMerchantMapping>();

  return result.results.filter((row) =>
    row.merchantId.length > 0 &&
    digestPattern.test(row.digest) &&
    uuidPattern.test(row.categoryId) && builtInCategoryIds.has(row.categoryId) &&
    Number.isSafeInteger(row.revision) && row.revision > 0,
  );
}
