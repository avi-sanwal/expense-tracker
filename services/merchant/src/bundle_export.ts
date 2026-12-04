export type VerifiedMerchantMapping = {
  merchantId: string;
  digest: string;
  scope: string;
  categoryId: string;
  revision: number;
};

const digestPattern = /^[0-9a-f]{64}$/;
const merchantIdPattern = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export const verifiedMerchantExportSql = `
    SELECT m.id AS merchantId, m.digest, c.scope, r.category_id AS categoryId, c.revision
    FROM current_mappings c
    JOIN merchants m ON m.id = c.merchant_id
    JOIN merchant_registry_metadata registry ON registry.merchant_id = m.id
      AND registry.category_mode = 'single'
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
      AND NOT EXISTS (
        SELECT 1 FROM current_merchant_suppressions suppression
        WHERE suppression.merchant_id = c.merchant_id AND suppression.scope = c.scope
          AND suppression.category_id = r.category_id
      )
    ORDER BY m.digest, c.scope
  `;

export async function exportVerifiedMerchantMappings(
  db: D1Database,
  builtInCategoryIds: ReadonlySet<string>,
): Promise<VerifiedMerchantMapping[]> {
  const result = await db.prepare(verifiedMerchantExportSql).all<VerifiedMerchantMapping>();
  return validateVerifiedMerchantMappings(result.results, builtInCategoryIds);
}

export function validateVerifiedMerchantMappings(rows: VerifiedMerchantMapping[], builtInCategoryIds: ReadonlySet<string>): VerifiedMerchantMapping[] {
  for (const row of rows) {
    if (typeof row.merchantId !== 'string' || !merchantIdPattern.test(row.merchantId) ||
        row.merchantId.length > 128 || row.scope !== row.merchantId ||
        typeof row.digest !== 'string' || !digestPattern.test(row.digest) ||
        typeof row.categoryId !== 'string' || !uuidPattern.test(row.categoryId) ||
        !builtInCategoryIds.has(row.categoryId) ||
        !Number.isSafeInteger(row.revision) || row.revision <= 0) {
      throw new Error('Invalid verified merchant export data');
    }
  }
  return rows;
}
