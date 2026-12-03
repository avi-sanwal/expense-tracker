import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import { setSuppression, isSuppressed } from '../src/suppression';

const category = '11111111-1111-4111-8111-111111111111';
const tuple = { merchantId: 'suppress-shop', scope: 'suppress-shop', categoryId: category };
beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(tuple.merchantId, 'suppression-digest').run();
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(tuple.merchantId, tuple.scope, 1, category, 'accepted', 'policy', JSON.stringify({ [category]: 5 })).run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind(tuple.merchantId, tuple.scope, 1).run();
});

it('records suppression and explicit release while preserving revisions and pointer', async () => {
  expect(await isSuppressed(env.DB, tuple)).toBe(false);
  await setSuppression(env.DB, tuple, 'suppress');
  expect(await isSuppressed(env.DB, tuple)).toBe(true);
  await expect(setSuppression(env.DB, tuple, 'suppress')).rejects.toThrow();
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind(tuple.merchantId).first<{revision:number}>())?.revision).toBe(1);
  await setSuppression(env.DB, tuple, 'release');
  expect(await isSuppressed(env.DB, tuple)).toBe(false);
  await expect(setSuppression(env.DB, tuple, 'release')).rejects.toThrow();
  expect((await env.DB.prepare('SELECT count(*) AS n FROM merchant_suppression_events WHERE merchant_id = ?').bind(tuple.merchantId).first<{n:number}>())?.n).toBe(2);
  await expect(env.DB.prepare('DELETE FROM merchant_suppression_events').run()).rejects.toThrow();
  await expect(env.DB.prepare("UPDATE merchant_suppression_events SET action = 'suppress'").run()).rejects.toThrow();
  const existing = await env.DB.prepare('SELECT id FROM merchant_suppression_events WHERE merchant_id = ? ORDER BY id LIMIT 1').bind(tuple.merchantId).first<{id:number}>();
  await expect(env.DB.prepare('INSERT OR REPLACE INTO merchant_suppression_events (id, merchant_id, scope, category_id, action) VALUES (?, ?, ?, ?, ?)')
    .bind(existing!.id, tuple.merchantId, tuple.scope, category, 'suppress').run()).rejects.toThrow();
  expect((await env.DB.prepare('SELECT count(*) AS n FROM mapping_revisions WHERE merchant_id = ?').bind(tuple.merchantId).first<{n:number}>())?.n).toBe(1);
});

it('rejects unknown merchants and noncanonical v1 scope without recording', async () => {
  const before = await env.DB.prepare('SELECT count(*) AS n FROM merchant_suppression_events').first<{n:number}>();
  await expect(setSuppression(env.DB, { ...tuple, merchantId: 'missing', scope: 'missing' }, 'suppress')).rejects.toThrow();
  await expect(setSuppression(env.DB, { ...tuple, scope: 'other' }, 'suppress')).rejects.toThrow();
  expect(await env.DB.prepare('SELECT count(*) AS n FROM merchant_suppression_events').first<{n:number}>()).toEqual(before);
});
