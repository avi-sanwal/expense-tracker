type Contribution = { digest: string; categoryId: string; requestId: string; requestHash: string; expiresAt: number };
type ConsensusPolicy = { version: string; minimum: number; numerator: number; denominator: number };

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const digestPattern = /^[0-9a-f]{64}$/;
const winner = `SELECT category_id FROM tallies WHERE merchant_id = ? AND scope = ?
  AND count >= ? AND count * ? >= ? * (SELECT sum(count) FROM tallies WHERE merchant_id = ? AND scope = ?)
  AND NOT EXISTS (SELECT 1 FROM tallies t2 WHERE t2.merchant_id = tallies.merchant_id
    AND t2.scope = tallies.scope AND t2.category_id <> tallies.category_id AND t2.count >= tallies.count)`;

export async function contribute(db: D1Database, input: Contribution, allowlist: ReadonlySet<string>,
  policy: ConsensusPolicy = { version: 'v1', minimum: 5, numerator: 3, denominator: 4 }): Promise<string> {
  if (!digestPattern.test(input.digest) || !digestPattern.test(input.requestHash) ||
      !uuid.test(input.categoryId) || !allowlist.has(input.categoryId) ||
      !/^[a-zA-Z0-9_-]{1,128}$/.test(input.requestId) ||
      !Number.isSafeInteger(input.expiresAt) || input.expiresAt <= 0 || allowlist.size > 1000 ||
      !/^[a-zA-Z0-9_.-]{1,64}$/.test(policy.version) ||
      !Number.isSafeInteger(policy.minimum) || policy.minimum < 1 || policy.minimum > 1000000000 ||
      !Number.isSafeInteger(policy.numerator) || !Number.isSafeInteger(policy.denominator) ||
      policy.numerator < 1 || policy.denominator < policy.numerator || policy.denominator > 1000) throw new Error('Invalid contribution');
  const merchant = await db.prepare('SELECT id FROM merchants WHERE digest = ?').bind(input.digest).first<{id: string}>();
  if (!merchant) throw new Error('Unknown merchant');
  const merchantId = merchant.id;
  const scope = merchantId;
  const operation = crypto.randomUUID();
  const bytes = new TextEncoder().encode(JSON.stringify([input.requestHash, input.digest, input.categoryId]));
  const requestHash = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)),
    (byte) => byte.toString(16).padStart(2, '0')).join('');
  const owned = 'EXISTS (SELECT 1 FROM receipts WHERE request_id = ? AND operation_id = ?)';
  const winnerArgs = [merchantId, scope, policy.minimum, policy.denominator, policy.numerator, merchantId, scope];
  await db.batch([
    db.prepare("INSERT INTO receipts (request_id, request_hash, response, expires_at, operation_id) VALUES (?, ?, '{}', ?, ?) ON CONFLICT(request_id) DO NOTHING")
      .bind(input.requestId, requestHash, input.expiresAt, operation),
    db.prepare(`INSERT INTO tallies (merchant_id, scope, category_id, count)
      SELECT ?, ?, ?, 1 WHERE ${owned}
      ON CONFLICT(merchant_id, scope, category_id) DO UPDATE SET count = count + 1`)
      .bind(merchantId, scope, input.categoryId, input.requestId, operation),
    db.prepare(`INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision, source)
      SELECT ?, c.merchant_id, c.scope, c.revision, 'rejected', 'consensus' FROM current_mappings c
      JOIN mapping_revisions r ON r.merchant_id = c.merchant_id AND r.scope = c.scope AND r.revision = c.revision
      WHERE c.merchant_id = ? AND c.scope = ? AND r.state = 'accepted' AND ${owned}
      AND NOT EXISTS (SELECT 1 FROM (${winner}) w WHERE w.category_id = r.category_id)`)
      .bind(operation, merchantId, scope, input.requestId, operation, ...winnerArgs),
    db.prepare(`INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot)
      SELECT ?, ?, COALESCE((SELECT max(revision) FROM mapping_revisions WHERE merchant_id = ? AND scope = ?), 0) + 1,
        w.category_id, 'accepted', ?, (SELECT json_group_object(category_id, count) FROM tallies WHERE merchant_id = ? AND scope = ?)
      FROM (${winner}) w WHERE ${owned} AND NOT EXISTS (
        SELECT 1 FROM current_mappings c WHERE c.merchant_id = ? AND c.scope = ?)`)
      .bind(merchantId, scope, merchantId, scope, policy.version, merchantId, scope, ...winnerArgs, input.requestId, operation, merchantId, scope),
    db.prepare(`INSERT INTO current_mappings (merchant_id, scope, revision)
      SELECT r.merchant_id, r.scope, r.revision FROM mapping_revisions r
      WHERE r.merchant_id = ? AND r.scope = ? AND r.revision = (SELECT max(revision) FROM mapping_revisions WHERE merchant_id = ? AND scope = ?)
      AND r.state = 'accepted' AND ${owned} AND NOT EXISTS (SELECT 1 FROM current_mappings c WHERE c.merchant_id = ? AND c.scope = ?)
      AND EXISTS (SELECT 1 FROM (${winner}) w WHERE w.category_id = r.category_id)`)
      .bind(merchantId, scope, merchantId, scope, input.requestId, operation, merchantId, scope, ...winnerArgs),
    db.prepare(`UPDATE receipts SET operation_id = NULL, response = COALESCE((SELECT CASE
      WHEN r.state = 'verified' AND EXISTS (SELECT 1 FROM (${winner}) w WHERE w.category_id <> r.category_id)
      THEN json_object('status', r.state, 'categoryId', r.category_id, 'revision', r.revision,
        'conflictCategoryId', (SELECT category_id FROM (${winner})))
      ELSE json_object('status', r.state, 'categoryId', r.category_id, 'revision', r.revision) END
      FROM current_mappings c JOIN mapping_revisions r ON r.merchant_id = c.merchant_id AND r.scope = c.scope AND r.revision = c.revision
      WHERE c.merchant_id = ? AND c.scope = ?), '{"status":"pending"}') WHERE request_id = ? AND operation_id = ?`)
      .bind(...winnerArgs, ...winnerArgs, merchantId, scope, input.requestId, operation),
  ]);
  const receipt = await db.prepare('SELECT request_hash, response FROM receipts WHERE request_id = ?').bind(input.requestId).first<{request_hash: string; response: string}>();
  if (!receipt) throw new Error('Contribution receipt unavailable');
  if (receipt.request_hash !== requestHash) throw new Error('Contribution request conflict');
  return receipt.response;
}

export async function clearExpiredReceipts(db: D1Database, now: number, limit: number): Promise<number> {
  if (!Number.isSafeInteger(now) || now <= 0 || !Number.isSafeInteger(limit) || limit < 1 || limit > 1000) {
    throw new Error('Invalid receipt cleanup');
  }
  const result = await db.prepare('DELETE FROM receipts WHERE request_id IN (SELECT request_id FROM receipts WHERE expires_at <= ? ORDER BY expires_at, request_id LIMIT ?)')
    .bind(now, limit).run();
  return result.meta.changes;
}
