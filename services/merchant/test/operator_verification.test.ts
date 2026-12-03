import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import { verifyCandidate } from '../src/operator_verification';

beforeAll(async () => { await applyD1Migrations(env.DB, env.TEST_MIGRATIONS); });
const category = '11111111-1111-4111-8111-111111111111';
const allowed = new Set([category]);
async function merchant(id: string) {
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(id, `${id}-digest`).run();
  await env.DB.prepare('INSERT INTO merchant_registry_metadata VALUES (?, ?, ?)').bind(id, 1, 'single').run();
}
async function pending(id: string, revision: number) { await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)').bind(id, id, revision, '11111111-1111-4111-8111-111111111111', 'pending').run(); }
const verify = (id: string, revision: number) => verifyCandidate(env.DB, { merchantId: id, scope: id, candidateRevision: revision, evidenceReference: 'https://example.org/evidence' }, allowed);

it('verifies current accepted evidence and changes pointer atomically', async () => {
  const id = 'verify-accepted'; await merchant(id);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(id, id, 1, '11111111-1111-4111-8111-111111111111', 'accepted', 'policy', '{"11111111-1111-4111-8111-111111111111":5}').run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind(id, id, 1).run();
  expect(await verify(id, 1)).toEqual({ revision: 2, categoryId: '11111111-1111-4111-8111-111111111111' });
  expect(await env.DB.prepare('SELECT state, candidate_revision, evidence_reference FROM mapping_revisions WHERE merchant_id = ? AND revision = 2').bind(id).first())
    .toMatchObject({ state: 'verified', candidate_revision: 1, evidence_reference: 'https://example.org/evidence' });
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(id).first<{revision:number}>())?.revision).toBe(2);
});

it('verifies the latest pending candidate without an existing pointer', async () => {
  const id = 'verify-pending'; await merchant(id); await pending(id, 1);
  expect(await verify(id, 1)).toEqual({ revision: 2, categoryId: '11111111-1111-4111-8111-111111111111' });
});

it('refuses unsupported scope, missing or multi metadata, unallowlisted and suppressed categories', async () => {
  const id = 'verify-invariants';
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(id, `${id}-digest`).run();
  await pending(id, 1);
  await expect(verify(id, 1)).rejects.toThrow();
  await env.DB.prepare('INSERT INTO merchant_registry_metadata VALUES (?, ?, ?)').bind(id, 1, 'multi').run();
  await expect(verify(id, 1)).rejects.toThrow();
  await env.DB.prepare('DELETE FROM merchant_registry_metadata WHERE merchant_id = ?').bind(id).run();
  await env.DB.prepare('INSERT INTO merchant_registry_metadata VALUES (?, ?, ?)').bind(id, 1, 'single').run();
  await expect(verifyCandidate(env.DB, { merchantId: id, scope: 'foreign', candidateRevision: 1, evidenceReference: 'https://example.org/evidence' }, allowed)).rejects.toThrow();
  await expect(verifyCandidate(env.DB, { merchantId: id, scope: id, candidateRevision: 1, evidenceReference: 'https://example.org/evidence' }, new Set())).rejects.toThrow();
  await env.DB.prepare('INSERT INTO merchant_suppression_events (merchant_id, scope, category_id, action) VALUES (?, ?, ?, ?)').bind(id, id, category, 'suppress').run();
  await expect(verify(id, 1)).rejects.toThrow();
  expect((await env.DB.prepare('SELECT count(*) AS n FROM mapping_revisions WHERE merchant_id = ?').bind(id).first<{n:number}>())?.n).toBe(1);
  expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(id).first()).toBeNull();
});

it('checks suppression inside the verification batch', async () => {
  const id = 'verify-suppression-race'; await merchant(id); await pending(id, 1);
  const db = new Proxy(env.DB, {
    get(target, property) {
      if (property === 'batch') return async (statements: D1PreparedStatement[]) => {
        await target.prepare('INSERT INTO merchant_suppression_events (merchant_id, scope, category_id, action) VALUES (?, ?, ?, ?)')
          .bind(id, id, category, 'suppress').run();
        return target.batch(statements);
      };
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    },
  });
  await expect(verifyCandidate(db, { merchantId: id, scope: id, candidateRevision: 1, evidenceReference: 'https://example.org/evidence' }, allowed)).rejects.toThrow();
  expect((await env.DB.prepare('SELECT count(*) AS n FROM mapping_revisions WHERE merchant_id = ?').bind(id).first<{n:number}>())?.n).toBe(1);
  expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(id).first()).toBeNull();
});

it('rejects stale, invalidated, missing and active-verified attempts without writes', async () => {
  const id = 'verify-guard'; await merchant(id); await pending(id, 1); await pending(id, 2);
  await expect(verify(id, 1)).rejects.toThrow();
  await expect(verify(id, 9)).rejects.toThrow();
  await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)').bind('verify-revoked', id, id, 2, 'revoked').run();
  await expect(verify(id, 2)).rejects.toThrow();
  await pending(id, 3); await verify(id, 3); await pending(id, 5);
  await expect(verify(id, 5)).rejects.toThrow();
  expect((await env.DB.prepare('SELECT count(*) AS n FROM mapping_revisions WHERE merchant_id = ?').bind(id).first<{n:number}>())?.n).toBe(5);
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(id).first<{revision:number}>())?.revision).toBe(4);
});

it('allows one competing verification and rejects invalid evidence without writing', async () => {
  const id = 'verify-race'; await merchant(id); await pending(id, 1);
  await expect(verifyCandidate(env.DB, { merchantId: id, scope: id, candidateRevision: 1, evidenceReference: 'http://example.org/private' }, allowed)).rejects.toThrow();
  await expect(verifyCandidate(env.DB, { merchantId: id, scope: id, candidateRevision: 1, evidenceReference: 'https://user:pass@example.org/' }, allowed)).rejects.toThrow();
  const results = await Promise.allSettled([verify(id, 1), verify(id, 1)]);
  expect(results.filter((result) => result.status === 'fulfilled')).toHaveLength(1);
  expect(results.filter((result) => result.status === 'rejected')).toHaveLength(1);
  expect((await env.DB.prepare('SELECT count(*) AS n FROM mapping_revisions WHERE merchant_id = ?').bind(id).first<{n:number}>())?.n).toBe(2);
});

it('rejects evidence URLs with queries, fragments, or credentials before writing', async () => {
  const id = 'verify-private-url'; await merchant(id); await pending(id, 1);
  for (const evidenceReference of [
    'https://example.org/evidence?token=sample',
    'https://example.org/evidence?next=https%3A%2F%2Fexample.org%2F%3Fx%3D1',
    'https://example.org/evidence#sample',
    'https://example.org/evidence?',
    'https://example.org/evidence#',
    'https://user:pass@example.org/evidence',
  ]) {
    await expect(verifyCandidate(env.DB, { merchantId: id, scope: id, candidateRevision: 1, evidenceReference }, allowed))
      .rejects.toThrow('Invalid verification request');
    expect((await env.DB.prepare('SELECT count(*) AS n FROM mapping_revisions WHERE merchant_id = ?').bind(id).first<{n:number}>())?.n).toBe(1);
    expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(id).first()).toBeNull();
  }
});
