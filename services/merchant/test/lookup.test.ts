import { env, applyD1Migrations, SELF } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import worker from '../src/index';
import { setSuppression } from '../src/suppression';

const digest = 'a'.repeat(64);
const endpoint = 'https://example.invalid/v1/merchants/lookup';
const lookup = (value: string) => SELF.fetch(endpoint, { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: value });
const categoryA = '11111111-1111-4111-8111-111111111111';
const categoryB = '22222222-2222-4222-8222-222222222222';

async function counts() {
  const tables = ['merchants', 'mapping_revisions', 'current_mappings', 'tallies',
    'receipts', 'verification_decisions', 'merchant_suppression_events'];
  return Promise.all(tables.map((table) => env.DB.prepare(`SELECT count(*) AS n FROM ${table}`).first()));
}

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('lookup-merchant', digest).run();
  await register('lookup-merchant', 'single');
});

async function register(id: string, mode: 'single' | 'multi') {
  await env.DB.prepare('INSERT INTO merchant_registry_metadata VALUES (?, 1, ?)').bind(id, mode).run();
}

it('reads the current committed revision and never writes', async () => {
  const before = await counts();
  const miss = await lookup(digest);
  expect(miss.status).toBe(404);
  expect(miss.headers.get('cache-control')).toBe('no-store');
  const unknown = await lookup('b'.repeat(64));
  expect(unknown.status).toBe(404);
  const utf8 = await SELF.fetch(endpoint, { method: 'POST', headers: { 'Content-Type': 'text/plain; charset=utf-8' }, body: 'b'.repeat(64) });
  expect(utf8.status).toBe(404);
  expect(await utf8.text()).toBe(await unknown.clone().text());
  expect(await unknown.text()).toBe(await miss.clone().text());
  expect(await counts()).toEqual(before);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-merchant', 'lookup-merchant', 1, categoryA, 'accepted', 'policy', JSON.stringify({ [categoryA]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('lookup-merchant', 'lookup-merchant', 1).run();
  const beforeHit = await counts();
  const hit = await lookup(digest);
  expect(hit.status).toBe(200);
  expect(hit.headers.get('cache-control')).toBe('no-store');
  expect(await hit.json()).toEqual({ categoryId: categoryA, status: 'accepted', revision: 1 });
  expect(await counts()).toEqual(beforeHit);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-merchant', 'lookup-merchant', 2, categoryA, 'verified', 1, 'evidence').run();
  await env.DB.prepare('UPDATE current_mappings SET revision = ? WHERE merchant_id = ? AND scope = ?').bind(2, 'lookup-merchant', 'lookup-merchant').run();
  expect(await (await lookup(digest)).json()).toEqual({ categoryId: categoryA, status: 'verified', revision: 2 });
  const suppression = { merchantId: 'lookup-merchant', scope: 'lookup-merchant', categoryId: categoryA };
  await setSuppression(env.DB, { ...suppression, categoryId: categoryB }, 'suppress');
  expect((await lookup(digest)).status).toBe(200);
  await setSuppression(env.DB, suppression, 'suppress');
  const beforeSuppressedRead = await counts();
  expect((await lookup(digest)).status).toBe(404);
  expect(await counts()).toEqual(beforeSuppressedRead);
  await setSuppression(env.DB, suppression, 'release');
  expect((await lookup(digest)).status).toBe(200);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-merchant', 'scope-two', 1, categoryB, 'accepted', 'policy', JSON.stringify({ [categoryB]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('lookup-merchant', 'scope-two', 1).run();
  const ambiguous = await lookup(digest);
  expect(ambiguous.status).toBe(404);
  expect(await ambiguous.text()).toBe(await miss.text());
  await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
    .bind('lookup-revoke-two', 'lookup-merchant', 'scope-two', 1, 'revoked').run();
  expect((await lookup(digest)).status).toBe(200);
  await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
    .bind('lookup-revoke-one', 'lookup-merchant', 'lookup-merchant', 2, 'revoked').run();
  expect((await lookup(digest)).status).toBe(404);
});

it('rejects malformed requests without exposing details', async () => {
  const before = await counts();
  for (const value of ['', 'A'.repeat(64), 'a'.repeat(63), 'a'.repeat(65), 'é'.repeat(64)]) {
    expect((await lookup(value)).status).toBe(400);
  }
  expect((await SELF.fetch(endpoint)).status).toBe(400);
  expect((await SELF.fetch(`${endpoint}?x=1`, { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: digest })).status).toBe(400);
  expect((await SELF.fetch(`https://example.invalid/v1/merchants/${digest}`)).status).not.toBe(200);
  expect((await SELF.fetch(endpoint, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: digest })).status).toBe(400);
  expect(await counts()).toEqual(before);
});

it('does not serve a lone foreign scope for a canonical merchant digest', async () => {
  const foreignDigest = 'd'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('scope-merchant', foreignDigest).run();
  await register('scope-merchant', 'single');
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('scope-merchant', 'foreign-scope', 1, categoryA, 'accepted', 'policy', JSON.stringify({ [categoryA]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('scope-merchant', 'foreign-scope', 1).run();
  const before = await counts();
  const result = await lookup(foreignDigest);
  expect(result.status).toBe(404);
  expect(await result.json()).toEqual({ error: 'not found' });
  expect(await counts()).toEqual(before);
});

it('rejects an oversized stream before accessing the database', async () => {
  let accessed = false;
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new TextEncoder().encode('a'.repeat(64)));
      controller.enqueue(new TextEncoder().encode('a'));
      controller.close();
    },
  });
  const response = await worker.fetch(new Request(endpoint, { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body }),
    { DB: { prepare() { accessed = true; throw new Error('unexpected'); } } });
  expect(response.status).toBe(400);
  expect(accessed).toBe(false);
});

it('does not return a malformed stored category', async () => {
  const corruptDigest = 'c'.repeat(64);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('lookup-corrupt', corruptDigest).run();
  await register('lookup-corrupt', 'single');
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('lookup-corrupt', 'lookup-corrupt', 1, 'not-a-uuid', 'accepted', 'policy', '{"not-a-uuid":5}').run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('lookup-corrupt', 'lookup-corrupt', 1).run();
  const before = await counts();
  const response = await lookup(corruptDigest);
  expect(response.status).toBe(404);
  expect(await response.json()).toEqual({ error: 'not found' });
  expect(await counts()).toEqual(before);
});

it('does not serve multi-category or unregistered canonical merchants', async () => {
  for (const [merchantId, token, mode] of [
    ['lookup-multi', 'e'.repeat(64), 'multi'],
    ['lookup-no-metadata', 'f'.repeat(64), null],
  ] as const) {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(merchantId, token).run();
    if (mode !== null) await register(merchantId, mode);
    await env.DB.prepare(`INSERT INTO mapping_revisions
      (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot)
      VALUES (?, ?, 1, ?, 'accepted', 'policy', ?)`)
      .bind(merchantId, merchantId, categoryA, JSON.stringify({ [categoryA]: 5 })).run();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, 1)')
      .bind(merchantId, merchantId).run();
    const result = await lookup(token);
    expect(result.status).toBe(404);
    expect(await result.json()).toEqual({ error: 'not found' });
  }
});

it('returns a bounded unavailable response on database error', async () => {
  const response = await worker.fetch(new Request(endpoint, { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: digest }), { DB: { prepare() { throw new Error('private'); } } });
  expect(response.status).toBe(503);
  expect(await response.text()).not.toContain('private');
  expect(response.headers.get('cache-control')).toBe('no-store');
});
