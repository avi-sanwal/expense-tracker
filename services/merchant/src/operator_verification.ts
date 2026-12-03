type VerificationInput = { merchantId: string; scope: string; candidateRevision: number; evidenceReference: string };
type VerifiedResult = { revision: number; categoryId: string };

export async function verifyCandidate(db: D1Database, input: VerificationInput): Promise<VerifiedResult> {
  if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(input.merchantId) || input.merchantId.length > 128 ||
      input.scope.length === 0 || input.scope.length > 128 || !/^[a-z0-9-]+$/.test(input.scope) ||
      !Number.isSafeInteger(input.candidateRevision) || input.candidateRevision < 1 ||
      input.candidateRevision >= Number.MAX_SAFE_INTEGER || input.evidenceReference.length > 2048 ||
      input.evidenceReference.trim() !== input.evidenceReference) {
    throw new Error('Invalid verification request');
  }
  let evidence: URL;
  try { evidence = new URL(input.evidenceReference); } catch { throw new Error('Invalid verification request'); }
  if (evidence.protocol !== 'https:' || evidence.username || evidence.password ||
      evidence.href.includes('?') || evidence.href.includes('#')) throw new Error('Invalid verification request');
  const { merchantId, scope, candidateRevision, evidenceReference } = input;
  const result = await db.batch<{revision: number; category_id: string}>([
    db.prepare(`INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference)
      VALUES (?, ?, (SELECT CASE WHEN COALESCE(max(revision), 0) < 9007199254740991
        THEN COALESCE(max(revision), 0) + 1 END FROM mapping_revisions WHERE merchant_id = ? AND scope = ?),
        (SELECT category_id FROM mapping_revisions candidate WHERE candidate.merchant_id = ? AND candidate.scope = ? AND candidate.revision = ?
          AND NOT EXISTS (SELECT 1 FROM current_mappings c JOIN mapping_revisions active ON active.merchant_id = c.merchant_id
            AND active.scope = c.scope AND active.revision = c.revision WHERE c.merchant_id = ? AND c.scope = ? AND active.state = 'verified')),
        'verified', ?, ?)`)
      .bind(merchantId, scope, merchantId, scope, merchantId, scope, candidateRevision, merchantId, scope, candidateRevision, evidenceReference),
    db.prepare(`INSERT INTO current_mappings (merchant_id, scope, revision)
      VALUES (?, ?, (SELECT max(revision) FROM mapping_revisions WHERE merchant_id = ? AND scope = ?))
      ON CONFLICT(merchant_id, scope) DO UPDATE SET revision = excluded.revision`)
      .bind(merchantId, scope, merchantId, scope),
    db.prepare(`SELECT revision, category_id FROM mapping_revisions WHERE merchant_id = ? AND scope = ?
      AND revision = (SELECT max(revision) FROM mapping_revisions WHERE merchant_id = ? AND scope = ?)`)
      .bind(merchantId, scope, merchantId, scope),
  ]);
  const row = result[2].results[0];
  if (!row || !Number.isSafeInteger(row.revision) || typeof row.category_id !== 'string') throw new Error('Verification result unavailable');
  return { revision: row.revision, categoryId: row.category_id };
}
