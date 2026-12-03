import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import { contribute, clearExpiredReceipts } from '../src/contribution';

const digest = 'd'.repeat(64);
const category = '11111111-1111-4111-8111-111111111111';
const other = '22222222-2222-4222-8222-222222222222';
const allowlist = new Set([category, other]);
const send = (requestId: string, categoryId = category) => contribute(env.DB, {
  digest, categoryId, requestId, requestHash: categoryId === category ? 'a'.repeat(64) : 'b'.repeat(64),
}, allowlist);

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('contribution-merchant', digest).run();
});

it('deduplicates concurrent exact retries and rejects changed content', async () => {
  const [a, b] = await Promise.all([send('retry-one'), send('retry-one')]);
  expect(a).toEqual(b);
  await expect(send('retry-one', other)).rejects.toThrow();
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?').bind('contribution-merchant').first<{count:number}>())?.count).toBe(1);
  expect((await env.DB.prepare('SELECT operation_id FROM receipts WHERE request_id = ?').bind('retry-one').first<{operation_id: string | null}>())?.operation_id).toBeNull();
  expect(a).not.toContain('operation');
});

it('makes one winner for concurrent conflicting bodies with the same key', async () => {
  const raceDigest = '9'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('race-merchant', raceDigest).run();
  const race = (categoryId: string) => contribute(env.DB, { digest: raceDigest, categoryId, requestId: 'conflict-race', requestHash: 'c'.repeat(64) }, allowlist);
  const outcomes = await Promise.allSettled([race(category), race(other)]);
  expect(outcomes.filter((value) => value.status === 'fulfilled')).toHaveLength(1);
  expect(outcomes.filter((value) => value.status === 'rejected')).toHaveLength(1);
  expect((await env.DB.prepare('SELECT sum(count) AS n FROM tallies WHERE merchant_id = ?').bind('race-merchant').first<{n: number}>())?.n).toBe(1);
});

it('keeps verified mappings while recording reports and supports bounded receipt cleanup', async () => {
  const merchantId = 'verified-contribution';
  const verifiedDigest = 'e'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(merchantId, verifiedDigest).run();
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
    .bind(merchantId, merchantId, 1, category, 'pending').run();
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(merchantId, merchantId, 2, category, 'verified', 1, 'public').run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind(merchantId, merchantId, 2).run();
  const result = await contribute(env.DB, { digest: verifiedDigest, categoryId: other, requestId: 'verified-report', requestHash: 'c'.repeat(64) }, allowlist);
  expect(JSON.parse(result)).toEqual({ status: 'verified', categoryId: category, revision: 2 });
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?').bind(merchantId).first<{count:number}>())?.count).toBe(1);
  for (const id of ['verified-two', 'verified-three', 'verified-four']) {
    await contribute(env.DB, { digest: verifiedDigest, categoryId: other, requestId: id, requestHash: 'c'.repeat(64) }, allowlist);
  }
  const conflictInput = { digest: verifiedDigest, categoryId: other, requestId: 'verified-five', requestHash: 'c'.repeat(64) };
  const conflict = await contribute(env.DB, conflictInput, allowlist);
  expect(JSON.parse(conflict)).toEqual({ status: 'verified', categoryId: category, revision: 2, conflictCategoryId: other });
  expect(await contribute(env.DB, conflictInput, allowlist)).toBe(conflict);
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(merchantId).first<{revision:number}>())?.revision).toBe(2);
  const candidate = await env.DB.prepare("SELECT revision, state, policy_version, tally_snapshot FROM mapping_revisions WHERE merchant_id = ? AND category_id = ? AND state = 'accepted'")
    .bind(merchantId, other).first<{revision:number; state:string; policy_version:string; tally_snapshot:string}>();
  expect(candidate).not.toBeNull();
  expect(candidate!.policy_version).toBe('v1');
  expect(JSON.parse(candidate!.tally_snapshot)[other]).toBe(5);
  await expect(env.DB.prepare('UPDATE current_mappings SET revision = ? WHERE merchant_id = ?')
    .bind(candidate!.revision, merchantId).run()).rejects.toThrow();
  await env.DB.prepare('UPDATE receipts SET expires_at = 1 WHERE request_id = ?').bind('verified-report').run();
  expect(await clearExpiredReceipts(env.DB, 1, 1)).toBe(1);
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?').bind(merchantId).first<{count:number}>())?.count).toBe(5);
  expect(await env.DB.prepare('SELECT revision FROM mapping_revisions WHERE merchant_id = ? AND revision = ?')
    .bind(merchantId, candidate!.revision).first()).not.toBeNull();
  await env.DB.prepare("INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, 'revoked')")
    .bind('revoke-verified', merchantId, merchantId, 2).run();
  expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(merchantId).first()).toBeNull();
  await env.DB.prepare('INSERT INTO current_mappings (merchant_id, scope, revision) VALUES (?, ?, ?)')
    .bind(merchantId, merchantId, candidate!.revision).run();
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(merchantId).first<{revision:number}>())?.revision).toBe(candidate!.revision);
});

it('returns its committed receipt even if cleanup follows the batch immediately', async () => {
  const raceDigest = '7'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('cleanup-race', raceDigest).run();
  const db = new Proxy(env.DB, {
    get(target, property) {
      if (property === 'batch') return async (statements: D1PreparedStatement[]) => {
        const result = await target.batch(statements);
        await target.prepare('DELETE FROM receipts WHERE request_id = ?').bind('cleanup-race-request').run();
        return result;
      };
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    },
  });
  const result = await contribute(db, {digest: raceDigest, categoryId: category,
    requestId: 'cleanup-race-request', requestHash: 'a'.repeat(64)}, allowlist);
  expect(JSON.parse(result)).toEqual({status: 'pending'});
  expect(await env.DB.prepare('SELECT request_id FROM receipts WHERE request_id = ?')
    .bind('cleanup-race-request').first()).toBeNull();
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?')
    .bind('cleanup-race').first<{count:number}>())?.count).toBe(1);
});

it('sets finite receipt expiry and recounts only after expiry cleanup', async () => {
  const expiryDigest = '8'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('expiry-merchant', expiryDigest).run();
  const input = {digest: expiryDigest, categoryId: category, requestId: 'expiry-test', requestHash: 'a'.repeat(64)};
  await contribute(env.DB, input, allowlist);
  const receipt = await env.DB.prepare('SELECT expires_at, unixepoch() AS now FROM receipts WHERE request_id = ?')
    .bind(input.requestId).first<{expires_at:number; now:number}>();
  expect(receipt!.expires_at - receipt!.now).toBeGreaterThanOrEqual(86390);
  expect(receipt!.expires_at - receipt!.now).toBeLessThanOrEqual(86400);
  await contribute(env.DB, input, allowlist);
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?')
    .bind('expiry-merchant').first<{count:number}>())?.count).toBe(1);
  await env.DB.prepare('UPDATE receipts SET expires_at = 1 WHERE request_id = ?').bind(input.requestId).run();
  expect(await clearExpiredReceipts(env.DB, 1, 1)).toBe(1);
  await contribute(env.DB, input, allowlist);
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?')
    .bind('expiry-merchant').first<{count:number}>())?.count).toBe(2);
});

it('accepts an independent fifth agreeing report', async () => {
  const fifthDigest = '6'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('fifth-merchant', fifthDigest).run();
  for (let i = 1; i <= 4; i++) {
    expect(JSON.parse(await contribute(env.DB, {digest: fifthDigest, categoryId: category,
      requestId: `fifth-${i}`, requestHash: 'a'.repeat(64)}, allowlist)).status).toBe('pending');
  }
  expect(JSON.parse(await contribute(env.DB, {digest: fifthDigest, categoryId: category,
    requestId: 'fifth-5', requestHash: 'a'.repeat(64)}, allowlist)).status).toBe('accepted');
});

it('invalidates a competing accepted revision when its consensus is lost', async () => {
  const driftDigest = '5'.repeat(64);
  const merchantId = 'verified-drift';
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(merchantId, driftDigest).run();
  await env.DB.prepare("INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, 1, ?, 'pending')")
    .bind(merchantId, merchantId, category).run();
  await env.DB.prepare("INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, 2, ?, 'verified', 1, 'public')")
    .bind(merchantId, merchantId, category).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, 2)').bind(merchantId, merchantId).run();
  const report = (requestId: string, categoryId: string) => contribute(env.DB, {
    digest: driftDigest, categoryId, requestId, requestHash: 'a'.repeat(64),
  }, allowlist);
  for (let i = 1; i <= 5; i++) await report(`drift-b-${i}`, other);
  const candidate = await env.DB.prepare("SELECT revision FROM mapping_revisions WHERE merchant_id = ? AND category_id = ? AND state = 'accepted'")
    .bind(merchantId, other).first<{revision:number}>();
  expect(candidate).not.toBeNull();
  await report('drift-a-1', category);
  const lost = await report('drift-a-2', category);
  expect(await report('drift-a-2', category)).toBe(lost);
  expect(await env.DB.prepare("SELECT id FROM verification_decisions WHERE merchant_id = ? AND revision = ? AND decision = 'rejected'")
    .bind(merchantId, candidate!.revision).first()).not.toBeNull();
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?')
    .bind(merchantId).first<{revision:number}>())?.revision).toBe(2);
  await env.DB.prepare("INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, 2, 'revoked')")
    .bind('drift-revoke', merchantId, merchantId).run();
  await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)')
    .bind(merchantId, merchantId, candidate!.revision).run()).rejects.toThrow();
  const recovered = JSON.parse(await report('drift-b-6', other));
  expect(recovered.status).toBe('accepted');
  expect(recovered.revision).not.toBe(candidate!.revision);
});

it('rolls back the receipt when a tally limit prevents the batch', async () => {
  const cappedDigest = 'f'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('capped-merchant', cappedDigest).run();
  await env.DB.prepare('INSERT INTO tallies VALUES (?, ?, ?, ?)').bind('capped-merchant', 'capped-merchant', category, 1000000000).run();
  await expect(contribute(env.DB, { digest: cappedDigest, categoryId: category, requestId: 'cap-failure', requestHash: 'd'.repeat(64) }, allowlist)).rejects.toThrow();
  expect(await env.DB.prepare('SELECT request_id FROM receipts WHERE request_id = ?').bind('cap-failure').first()).toBeNull();
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?').bind('capped-merchant').first<{count:number}>())?.count).toBe(1000000000);
});

it('rejects malformed or unallowlisted input without writes', async () => {
  const before = await env.DB.prepare('SELECT count(*) AS n FROM receipts').first();
  await expect(contribute(env.DB, { digest, categoryId: 'private', requestId: 'bad', requestHash: 'a'.repeat(64) }, allowlist)).rejects.toThrow();
  await expect(contribute(env.DB, { digest, categoryId: category, requestId: 'bad', requestHash: 'invalid' }, allowlist)).rejects.toThrow();
  expect(await env.DB.prepare('SELECT count(*) AS n FROM receipts').first()).toEqual(before);
});

it('accepts on the fifth agreeing report and invalidates a drifted result', async () => {
  for (const id of ['two', 'three', 'four']) await send(id);
  expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('contribution-merchant').first()).toBeNull();
  await send('five');
  expect((await env.DB.prepare('SELECT r.state FROM current_mappings c JOIN mapping_revisions r ON r.merchant_id = c.merchant_id AND r.scope = c.scope AND r.revision = c.revision WHERE c.merchant_id = ?').bind('contribution-merchant').first<{state:string}>())?.state).toBe('accepted');
  await send('six', other);
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('contribution-merchant').first<{revision:number}>())?.revision).toBe(1);
  await send('seven', other);
  expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('contribution-merchant').first()).toBeNull();
  expect((await env.DB.prepare('SELECT count(*) AS n FROM verification_decisions WHERE merchant_id = ? AND decision = ? AND source = ?').bind('contribution-merchant', 'rejected', 'consensus').first<{n:number}>())?.n).toBe(1);
  await send('eight');
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('contribution-merchant').first<{revision:number}>())?.revision).toBe(2);
});
