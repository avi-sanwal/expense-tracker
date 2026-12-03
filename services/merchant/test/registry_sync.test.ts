import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';
import { syncPublicRegistry } from '../src/registry_sync';
import { validatePublicRegistry } from '../src/registry';

const entry = (id: string, name: string, categoryMode = 'single') => ({ id, categoryMode, aliases: [{ name, provenance: 'public-source' }] });
const artifact = (...merchants: ReturnType<typeof entry>[]) => ({ version: 1, merchants });
beforeAll(async () => { await applyD1Migrations(env.DB, env.TEST_MIGRATIONS); });

it('syncs curated entries idempotently without changing live mappings', async () => {
  const source = artifact(entry('sync-shop', 'Sync Shop'));
  await syncPublicRegistry(env.DB, source);
  await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind('sync-shop', 'sync-shop', 1, 'category-a', 'accepted', 'policy', '{"category-a":5}').run();
  await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('sync-shop', 'sync-shop', 1).run();
  await syncPublicRegistry(env.DB, source);
  expect((await env.DB.prepare('SELECT count(*) AS n FROM merchants WHERE id = ?').bind('sync-shop').first<{n:number}>())?.n).toBe(1);
  expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('sync-shop').first<{revision:number}>())?.revision).toBe(1);
  await expect(env.DB.prepare('UPDATE merchants SET digest = ? WHERE id = ?').bind('changed', 'sync-shop').run()).rejects.toThrow();
  await expect(env.DB.prepare('DELETE FROM merchants WHERE id = ?').bind('sync-shop').run()).rejects.toThrow();
});

it('rolls back the batch on a curated metadata conflict', async () => {
  await syncPublicRegistry(env.DB, artifact(entry('existing-shop', 'Existing Shop')));
  await expect(syncPublicRegistry(env.DB, artifact(entry('new-shop', 'New Shop'), entry('existing-shop', 'Existing Shop', 'multi')))).rejects.toThrow();
  expect(await env.DB.prepare('SELECT id FROM merchants WHERE id = ?').bind('new-shop').first()).toBeNull();
});

it('rejects an existing identity drift atomically', async () => {
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('drift-shop', 'wrong-digest').run();
  await expect(syncPublicRegistry(env.DB, artifact(entry('before-drift', 'Before Drift'), entry('drift-shop', 'Drift Shop')))).rejects.toThrow();
  expect(await env.DB.prepare('SELECT id FROM merchants WHERE id = ?').bind('before-drift').first()).toBeNull();
});

it('rolls back on a digest owned by another identity', async () => {
  const target = entry('collision-target', 'Collision Target');
  const digest = (await validatePublicRegistry(artifact(target))).merchants[0].digest;
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('digest-owner', digest).run();
  await expect(syncPublicRegistry(env.DB, artifact(entry('before-collision', 'Before Collision'), target))).rejects.toThrow();
  expect(await env.DB.prepare('SELECT id FROM merchants WHERE id = ?').bind('before-collision').first()).toBeNull();
});

it('rejects existing alias ownership changes and oversized batches', async () => {
  await syncPublicRegistry(env.DB, artifact(entry('alias-owner', 'Shared Alias')));
  await expect(syncPublicRegistry(env.DB, artifact(entry('alias-other', 'Shared Alias')))).rejects.toThrow();
  expect(await env.DB.prepare('SELECT id FROM merchants WHERE id = ?').bind('alias-other').first()).toBeNull();
  const entries = Array.from({ length: 34 }, (_, index) => entry(`large-${index}`, `Large ${index}`));
  await expect(syncPublicRegistry(env.DB, artifact(...entries))).rejects.toThrow();
  expect(await env.DB.prepare('SELECT id FROM merchants WHERE id = ?').bind('large-0').first()).toBeNull();
});

it('rolls back a later batch whose punctuation normalizes to an existing alias', async () => {
  await syncPublicRegistry(env.DB, artifact(entry('punctuation-owner', 'Punctuation-Shop')));
  await expect(syncPublicRegistry(env.DB, artifact(entry('before-alias', 'Before Alias'), entry('punctuation-other', 'Punctuation Shop')))).rejects.toThrow();
  expect(await env.DB.prepare('SELECT id FROM merchants WHERE id = ?').bind('before-alias').first()).toBeNull();
});
