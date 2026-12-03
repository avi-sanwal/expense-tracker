import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import { dispatchLocalOperator } from '../src/operator_dispatch';

const category = '11111111-1111-4111-8111-111111111111';
const target = { kind: 'local' as const, db: env.DB };
const allowed = new Set([category]);
beforeAll(async () => { await applyD1Migrations(env.DB, env.TEST_MIGRATIONS); });

it('syncs, verifies, exports, suppresses, and releases through local D1', async () => {
  const registry = { version: 1, merchants: [{ id: 'operator-shop', categoryMode: 'single', aliases: [{ name: 'Operator Shop', provenance: 'public-source' }] }] };
  expect(await dispatchLocalOperator(target, { kind: 'sync', registry }, allowed)).toEqual({ ok: true });
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
    .bind('operator-shop', 'operator-shop', 1, category, 'pending').run();
  const tuple = { merchantId: 'operator-shop', scope: 'operator-shop', categoryId: category };
  expect(await dispatchLocalOperator(target, { kind: 'verify', merchantId: tuple.merchantId, scope: tuple.scope, candidateRevision: 1, evidenceReference: 'https://example.org/evidence' }, allowed))
    .toEqual({ ok: true, revision: 2, categoryId: category });
  const exported = await dispatchLocalOperator(target, { kind: 'export' }, allowed);
  expect(exported.ok && 'mappings' in exported && exported.mappings).toHaveLength(1);
  expect(await dispatchLocalOperator(target, { kind: 'suppress', ...tuple }, allowed)).toEqual({ ok: true });
  expect(await dispatchLocalOperator(target, { kind: 'export' }, allowed)).toEqual({ ok: true, mappings: [] });
  expect(await dispatchLocalOperator(target, { kind: 'release', ...tuple }, allowed)).toEqual({ ok: true });
  expect(await dispatchLocalOperator(target, { kind: 'export' }, allowed)).toEqual(exported);
});

it('returns a static failure without exposing supplied data', async () => {
  const result = await dispatchLocalOperator(target, { kind: 'sync', registry: { private: 'private-value' } }, allowed);
  expect(result).toEqual({ ok: false, error: 'operation_failed' });
  expect(JSON.stringify(result)).not.toContain('private-value');
});
