import { env, applyD1Migrations, SELF } from 'cloudflare:test';
import type { D1Migration } from 'cloudflare:test';
import { beforeEach, describe, expect, it } from 'vitest';

declare global {
  namespace Cloudflare {
    interface Env { DB: D1Database; TEST_MIGRATIONS: D1Migration[] }
  }
}

describe('local merchant database', () => {
  beforeEach(async () => {
    await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  });

  it('applies migrations again without changing data', async () => {
    await env.DB.prepare('INSERT INTO merchants (id, digest) VALUES (?, ?)').bind('merchant-a', 'digest-a').run();
    await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
    expect((await env.DB.prepare('SELECT count(*) AS n FROM merchants').first<{n: number}>())?.n).toBe(1);
  });

  it('keeps tallies after retry receipts expire', async () => {
    await env.DB.batch([
      env.DB.prepare('INSERT INTO merchants (id, digest) VALUES (?, ?)').bind('merchant-tally', 'digest-tally'),
      env.DB.prepare('INSERT INTO tallies (merchant_id, scope, category_id, count) VALUES (?, ?, ?, ?)').bind('merchant-tally', 'default', 'category-a', 5),
      env.DB.prepare('INSERT INTO receipts (request_id, request_hash, response, expires_at) VALUES (?, ?, ?, ?)').bind('request-a', 'hash-a', 'response-a', 1),
      env.DB.prepare('DELETE FROM receipts WHERE expires_at <= ?').bind(1),
    ]);
    expect((await env.DB.prepare('SELECT count FROM tallies').first<{count: number}>())?.count).toBe(5);
  });

  it('rolls back a batch when a constraint fails', async () => {
    await expect(env.DB.batch([
      env.DB.prepare('INSERT INTO merchants (id, digest) VALUES (?, ?)').bind('merchant-rollback', 'digest-rollback'),
      env.DB.prepare('INSERT INTO tallies (merchant_id, scope, category_id, count) VALUES (?, ?, ?, ?)').bind('merchant-rollback', 'default', 'category-a', -1),
    ])).rejects.toThrow();
    expect((await env.DB.prepare("SELECT count(*) AS n FROM merchants WHERE id = 'merchant-rollback'").first<{n: number}>())?.n).toBe(0);
  });

  it('rejects invalid references and duplicate digests', async () => {
    await expect(env.DB.prepare('INSERT INTO tallies VALUES (?, ?, ?, ?)').bind('missing', 'default', 'category-a', 1).run()).rejects.toThrow();
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-unique', 'digest-unique').run();
    await expect(env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-b', 'digest-unique').run()).rejects.toThrow();
  });

  it('scopes the current revision and verification decision to an existing mapping', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-map', 'digest-map').run();
    await env.DB.prepare('INSERT INTO mapping_revisions VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-map', 'default', 1, 'category-a', 'accepted').run();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)')
      .bind('merchant-map', 'default', 1).run();
    await env.DB.prepare('INSERT INTO verification_decisions VALUES (?, ?, ?, ?, ?)')
      .bind('decision-a', 'merchant-map', 'default', 1, 'verified').run();
    await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)')
      .bind('merchant-map', 'other', 1).run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO verification_decisions VALUES (?, ?, ?, ?, ?)')
      .bind('decision-b', 'merchant-map', 'default', 2, 'verified').run()).rejects.toThrow();
  });

  it('keeps standalone revisions immutable and requires integer revisions', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-immutable', 'digest-immutable').run();
    await env.DB.prepare('INSERT INTO mapping_revisions VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-immutable', 'default', 1, 'category-a', 'accepted').run();
    await expect(env.DB.prepare("UPDATE mapping_revisions SET category_id = 'category-b' WHERE merchant_id = ?")
      .bind('merchant-immutable').run()).rejects.toThrow();
    await expect(env.DB.prepare('DELETE FROM mapping_revisions WHERE merchant_id = ?')
      .bind('merchant-immutable').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO mapping_revisions VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-immutable', 'default', 1.5, 'category-a', 'pending').run()).rejects.toThrow();
  });

  it('returns a bounded not-found response', async () => {
    const response = await SELF.fetch('https://example.invalid/anything');
    expect(response.status).toBe(404);
    expect(await response.text()).toBe('Not found');
  });
});
