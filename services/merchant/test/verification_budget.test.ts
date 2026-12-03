import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, beforeEach, expect, it } from 'vitest';
import { reserveVerification } from '../src/verification_budget';

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  for (const [id, digest] of [['budget-a', 'a'.repeat(64)], ['budget-b', 'b'.repeat(64)], ['budget-c', 'c'.repeat(64)]]) {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(id, digest).run();
  }
});

beforeEach(async () => {
  await env.DB.prepare('DELETE FROM verification_budget').run();
});

it('enforces independent per-merchant and global limits without spending on denial', async () => {
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 3, merchant: 1 })).toBe(true);
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 3, merchant: 1 })).toBe(false);
  expect(await reserveVerification(env.DB, 'f'.repeat(64), { global: 3, merchant: 1 })).toBe(false);
  expect(await reserveVerification(env.DB, 'b'.repeat(64), { global: 3, merchant: 1 })).toBe(true);
  expect((await env.DB.prepare("SELECT count FROM verification_budget WHERE key = 'global'").first<{count: number}>())?.count).toBe(2);
});

it('serializes concurrent reservations against the global boundary', async () => {
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 3, merchant: 1 })).toBe(true);
  expect(await reserveVerification(env.DB, 'b'.repeat(64), { global: 3, merchant: 1 })).toBe(true);
  const outcomes = await Promise.all(Array.from({length: 5}, () => reserveVerification(env.DB, 'c'.repeat(64), { global: 3, merchant: 5 })));
  expect(outcomes.filter(Boolean)).toHaveLength(1);
  expect((await env.DB.prepare("SELECT count FROM verification_budget WHERE key = 'global'").first<{count: number}>())?.count).toBe(3);
});

it('rejects invalid limits and a regressed service day', async () => {
  await expect(reserveVerification(env.DB, 'c'.repeat(64), { global: 0, merchant: 1 })).rejects.toThrow();
  for (let i = 0; i < 3; i++) expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 3, merchant: 3 })).toBe(true);
  await env.DB.prepare("UPDATE verification_budget SET day = CAST(unixepoch() / 86400 AS INTEGER) + 1 WHERE key = 'global'").run();
  expect(await reserveVerification(env.DB, 'b'.repeat(64), { global: 10, merchant: 10 })).toBe(false);
  expect((await env.DB.prepare("SELECT count FROM verification_budget WHERE key = 'global'").first<{count: number}>())?.count).toBe(3);
});

it('resets counters when the UTC day advances', async () => {
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 1, merchant: 1 })).toBe(true);
  await env.DB.prepare('UPDATE verification_budget SET day = CAST(unixepoch() / 86400 AS INTEGER) - 1').run();
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 1, merchant: 1 })).toBe(true);
  expect((await env.DB.prepare("SELECT count FROM verification_budget WHERE key = 'global'").first<{count: number}>())?.count).toBe(1);
});

it('fails closed if the merchant day is ahead or storage fails', async () => {
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 1, merchant: 1 })).toBe(true);
  await env.DB.prepare("UPDATE verification_budget SET day = CAST(unixepoch() / 86400 AS INTEGER) + 1 WHERE key = 'merchant:budget-a'").run();
  expect(await reserveVerification(env.DB, 'a'.repeat(64), { global: 10, merchant: 10 })).toBe(false);
  expect((await env.DB.prepare("SELECT count FROM verification_budget WHERE key = 'global'").first<{count: number}>())?.count).toBe(1);
  await expect(reserveVerification({ prepare() { throw new Error('storage unavailable'); } },
    'a'.repeat(64), { global: 10, merchant: 10 })).rejects.toThrow();
});
