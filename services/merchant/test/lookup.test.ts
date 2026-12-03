import { env, applyD1Migrations, SELF } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import worker from '../src/index';

const digest = 'a'.repeat(64);
const endpoint = `https://example.invalid/v1/merchants/${digest}`;
const categoryA = '11111111-1111-4111-8111-111111111111';
const categoryB = '22222222-2222-4222-8222-222222222222';

async function counts() {
  const tables = ['merchants', 'mapping_revisions', 'current_mappings', 'tallies', 'receipts', 'verification_decisions'];
  return Promise.all(tables.map((table) => env.DB.prepare(`SELECT count(*) AS n FROM ${table}`).first()));
}

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('lookup-merchant', digest).run();
});

it('reads the current committed revision and never writes', async () => {
  const before = await counts();
  const miss = await SELF.fetch(endpoint);
  expect(miss.status).toBe(404);
  expect(miss.headers.get('cache-control')).toBe('no-store');
  const unknown = await SELF.fetch(`https://example.invalid/v1/merchants/${'b'.repeat(64)}`);
  expect(unknown.status).toBe(404);
  expect(await unknown.text()).toBe(await miss.clone().text());
  expect(await counts()).toEqual(before);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-merchant', 'scope-one', 1, categoryA, 'accepted', 'policy', JSON.stringify({ [categoryA]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('lookup-merchant', 'scope-one', 1).run();
  const beforeHit = await counts();
  const hit = await SELF.fetch(endpoint);
  expect(hit.status).toBe(200);
  expect(hit.headers.get('cache-control')).toBe('no-store');
  expect(await hit.json()).toEqual({ categoryId: categoryA, status: 'accepted', revision: 1 });
  expect(await counts()).toEqual(beforeHit);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-merchant', 'scope-one', 2, categoryA, 'verified', 1, 'evidence').run();
  await env.DB.prepare('UPDATE current_mappings SET revision = ? WHERE merchant_id = ? AND scope = ?').bind(2, 'lookup-merchant', 'scope-one').run();
  expect(await (await SELF.fetch(endpoint)).json()).toEqual({ categoryId: categoryA, status: 'verified', revision: 2 });
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-merchant', 'scope-two', 1, categoryB, 'accepted', 'policy', JSON.stringify({ [categoryB]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('lookup-merchant', 'scope-two', 1).run();
  const ambiguous = await SELF.fetch(endpoint);
  expect(ambiguous.status).toBe(404);
  expect(await ambiguous.text()).toBe(await miss.text());
  await env.DB.prepare('INSERT INTO verification_decisions VALUES (?, ?, ?, ?, ?)')
    .bind('lookup-revoke-two', 'lookup-merchant', 'scope-two', 1, 'revoked').run();
  expect((await SELF.fetch(endpoint)).status).toBe(200);
  await env.DB.prepare('INSERT INTO verification_decisions VALUES (?, ?, ?, ?, ?)')
    .bind('lookup-revoke-one', 'lookup-merchant', 'scope-one', 2, 'revoked').run();
  expect((await SELF.fetch(endpoint)).status).toBe(404);
});

it('rejects malformed requests without exposing details', async () => {
  for (const path of ['/v1/merchants/ABC', `/v1/merchants/${digest}?x=1`, `/v1/merchants/${digest}/extra`]) {
    const response = await SELF.fetch(`https://example.invalid${path}`);
    expect(response.status).toBe(400);
    expect(response.headers.get('cache-control')).toBe('no-store');
  }
  const response = await SELF.fetch(endpoint, { method: 'POST', body: 'private' });
  expect(response.status).toBe(400);
});

it('does not return a malformed stored category', async () => {
  const corruptDigest = 'c'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('lookup-corrupt', corruptDigest).run();
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-corrupt', 'scope', 1, 'not-a-uuid', 'accepted', 'policy', '{"not-a-uuid":5}').run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('lookup-corrupt', 'scope', 1).run();
  const before = await counts();
  const response = await SELF.fetch(`https://example.invalid/v1/merchants/${corruptDigest}`);
  expect(response.status).toBe(404);
  expect(await response.json()).toEqual({ error: 'not found' });
  expect(await counts()).toEqual(before);
});

it('returns a bounded unavailable response on database error', async () => {
  const response = await worker.fetch(new Request(endpoint), { DB: { prepare() { throw new Error('private'); } } });
  expect(response.status).toBe(503);
  expect(await response.text()).not.toContain('private');
  expect(response.headers.get('cache-control')).toBe('no-store');
});
