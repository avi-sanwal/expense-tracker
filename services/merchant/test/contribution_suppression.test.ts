import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import { contribute, ContributionSuppressed } from '../src/contribution';
import { setSuppression } from '../src/suppression';

const digest = '8'.repeat(64);
const a = '11111111-1111-4111-8111-111111111111';
const b = '22222222-2222-4222-8222-222222222222';
const allowed = new Set([a, b]);
const send = (requestId: string, categoryId = a) => contribute(env.DB, { digest, categoryId, requestId, requestHash: 'a'.repeat(64) }, allowed);
const tuple = { merchantId: 'suppressed-contribution', scope: 'suppressed-contribution', categoryId: a };
beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(tuple.merchantId, digest).run();
});

it('blocks new and expired suppressed submissions while retaining exact retries', async () => {
  const first = await send('suppression-retry');
  await setSuppression(env.DB, tuple, 'suppress');
  expect(await send('suppression-retry')).toBe(first);
  await expect(send('suppression-retry', b)).rejects.toThrow();
  await expect(send('suppression-new')).rejects.toBeInstanceOf(ContributionSuppressed);
  expect(await env.DB.prepare('SELECT request_id FROM receipts WHERE request_id = ?').bind('suppression-new').first()).toBeNull();
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ? AND category_id = ?').bind(tuple.merchantId, a).first<{count:number}>())?.count).toBe(1);
  await env.DB.prepare('UPDATE receipts SET expires_at = 1 WHERE request_id = ?').bind('suppression-retry').run();
  await expect(send('suppression-retry')).rejects.toBeInstanceOf(ContributionSuppressed);
  expect((await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ? AND category_id = ?').bind(tuple.merchantId, a).first<{count:number}>())?.count).toBe(1);
});

it('blocks if suppression arrives after merchant lookup but before the atomic batch', async () => {
  const raceDigest = '9'.repeat(64);
  const raceTuple = { merchantId: 'suppression-race', scope: 'suppression-race', categoryId: a };
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(raceTuple.merchantId, raceDigest).run();
  const db = new Proxy(env.DB, {
    get(target, property) {
      if (property === 'batch') return async (statements: D1PreparedStatement[]) => {
        await setSuppression(target, raceTuple, 'suppress');
        return target.batch(statements);
      };
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    },
  });
  await expect(contribute(db, { digest: raceDigest, categoryId: a, requestId: 'suppression-race', requestHash: 'a'.repeat(64) }, allowed)).rejects.toBeInstanceOf(ContributionSuppressed);
  expect(await env.DB.prepare('SELECT request_id FROM receipts WHERE request_id = ?').bind('suppression-race').first()).toBeNull();
  expect(await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?').bind(raceTuple.merchantId).first()).toBeNull();
});

it('does not promote a suppressed real winner or expose a suppressed current mapping', async () => {
  await env.DB.prepare('INSERT INTO tallies VALUES (?, ?, ?, ?) ON CONFLICT(merchant_id, scope, category_id) DO UPDATE SET count = 5').bind(tuple.merchantId, tuple.scope, a, 5).run();
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(tuple.merchantId, tuple.scope, 1, a, 'accepted', 'policy', JSON.stringify({ [a]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind(tuple.merchantId, tuple.scope, 1).run();
  expect(JSON.parse(await send('other-report', b))).toEqual({ status: 'pending' });
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(tuple.merchantId).first<{revision:number}>())?.revision).toBe(1);
});
