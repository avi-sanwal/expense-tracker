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
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-map', 'default', 1, 'category-a', 'accepted', 'policy', '{"category-a":5}').run();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)')
      .bind('merchant-map', 'default', 1).run();
    await expect(env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('decision-a', 'merchant-map', 'default', 1, 'verified').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)')
      .bind('merchant-map', 'other', 1).run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('decision-b', 'merchant-map', 'default', 2, 'revoked').run()).rejects.toThrow();
  });

  it('keeps standalone revisions immutable and requires integer revisions', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-immutable', 'digest-immutable').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-immutable', 'default', 1, 'category-a', 'pending').run();
    await expect(env.DB.prepare("UPDATE mapping_revisions SET category_id = 'category-b' WHERE merchant_id = ?")
      .bind('merchant-immutable').run()).rejects.toThrow();
    await expect(env.DB.prepare('DELETE FROM mapping_revisions WHERE merchant_id = ?')
      .bind('merchant-immutable').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT OR REPLACE INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-immutable', 'default', 1, 'category-b', 'pending').run()).rejects.toThrow();
    expect(await env.DB.prepare('SELECT category_id, state FROM mapping_revisions WHERE merchant_id = ?')
      .bind('merchant-immutable').first()).toMatchObject({ category_id: 'category-a', state: 'pending' });
    await expect(env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-immutable', 'default', 1.5, 'category-a', 'pending').run()).rejects.toThrow();
  });

  it('returns a bounded not-found response', async () => {
    const response = await SELF.fetch('https://example.invalid/anything');
    expect(response.status).toBe(404);
    expect(await response.text()).toBe('Not found');
  });

  it('retains accepted evidence and binds verified revisions to their candidate', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-evidence', 'digest-evidence').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 1, 'category-a', 'accepted', 'policy-1', '{"category-a":5}').run();
    await env.DB.prepare('INSERT INTO tallies VALUES (?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 'category-a', 8).run();
    expect((await env.DB.prepare('SELECT tally_snapshot FROM mapping_revisions WHERE merchant_id = ?')
      .bind('merchant-evidence').first<{tally_snapshot: string}>())?.tally_snapshot).toBe('{"category-a":5}');
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-evidence', 'scope-a', 1).run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 2, 'category-a', 'verified', 1, 'public-evidence').run();
    await expect(env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 3, 'category-b', 'verified', 1, 'public-evidence').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 4, 'category-a', 'verified', 9, 'public-evidence').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 5, 'category-a', 'accepted').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 5, 'category-a', 'accepted', 'policy-1', '{"category-a":-1}').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 5, 'category-a', 'verified', 2, 'public-evidence').run()).rejects.toThrow();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 6, 'category-a', 'pending').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-evidence', 'scope-a', 7, 'category-a', 'verified', 6, 'public-evidence').run();
  });

  it('clears only the revoked current revision and never permits rebinding it', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-lifecycle', 'digest-lifecycle').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-lifecycle', 'scope-a', 1, 'category-a', 'pending').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-lifecycle', 'scope-a', 2, 'category-a', 'accepted', 'policy', '{"category-a":5}').run();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-lifecycle', 'scope-a', 2).run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-lifecycle', 'scope-a', 3, 'category-a', 'accepted', 'policy', '{"category-a":5}').run();
    await env.DB.prepare('UPDATE current_mappings SET revision = ? WHERE merchant_id = ? AND scope = ?')
      .bind(3, 'merchant-lifecycle', 'scope-a').run();
    await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('stale-revoke', 'merchant-lifecycle', 'scope-a', 2, 'revoked').run();
    expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('merchant-lifecycle').first<{revision: number}>())?.revision).toBe(3);
    await expect(env.DB.prepare('UPDATE current_mappings SET revision = ? WHERE merchant_id = ?').bind(2, 'merchant-lifecycle').run()).rejects.toThrow();
    await expect(env.DB.prepare('DELETE FROM verification_decisions WHERE id = ?').bind('stale-revoke').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT OR REPLACE INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('stale-revoke', 'merchant-lifecycle', 'scope-a', 2, 'verified').run()).rejects.toThrow();
    await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('current-revoke', 'merchant-lifecycle', 'scope-a', 3, 'revoked').run();
    expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('merchant-lifecycle').first()).toBeNull();
    await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-lifecycle', 'scope-a', 3).run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-lifecycle', 'scope-a', 1).run()).rejects.toThrow();
    expect((await env.DB.prepare('SELECT state FROM mapping_revisions WHERE merchant_id = ? AND revision = 2').bind('merchant-lifecycle').first<{state: string}>())?.state).toBe('accepted');
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-lifecycle', 'scope-a', 4, 'category-a', 'pending').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-lifecycle', 'scope-a', 5, 'category-a', 'verified', 4, 'evidence').run();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-lifecycle', 'scope-a', 5).run();
    await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('verified-revoke', 'merchant-lifecycle', 'scope-a', 5, 'revoked').run();
    expect(await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('merchant-lifecycle').first()).toBeNull();
    await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-lifecycle', 'scope-a', 5).run()).rejects.toThrow();
  });

  it('verifies only current accepted or latest non-invalidated pending candidates', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-candidate', 'digest-candidate').run();
    const insert = (revision: number, state: string, candidate: number | null = null) =>
      env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')
        .bind('merchant-candidate', 'scope', revision, 'category-a', state, state === 'accepted' ? 'policy' : null,
          state === 'accepted' ? '{"category-a":5}' : null, candidate, candidate === null ? null : 'evidence').run();
    await insert(1, 'accepted');
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-candidate', 'scope', 1).run();
    await insert(2, 'accepted');
    await env.DB.prepare('UPDATE current_mappings SET revision = 2 WHERE merchant_id = ?').bind('merchant-candidate').run();
    await expect(insert(3, 'verified', 1)).rejects.toThrow();
    await insert(3, 'verified', 2);
    await env.DB.prepare('UPDATE current_mappings SET revision = 3 WHERE merchant_id = ?').bind('merchant-candidate').run();
    await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('stale-candidate-revoke', 'merchant-candidate', 'scope', 2, 'revoked').run();
    expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('merchant-candidate').first<{revision: number}>())?.revision).toBe(3);
    await expect(insert(4, 'verified', 2)).rejects.toThrow();
    await insert(4, 'pending');
    await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)')
      .bind('pending-revoke', 'merchant-candidate', 'scope', 4, 'revoked').run();
    await expect(insert(5, 'verified', 4)).rejects.toThrow();
    await insert(5, 'pending');
    await insert(6, 'pending');
    await expect(insert(7, 'verified', 5)).rejects.toThrow();
    await insert(7, 'verified', 6);
  });

  it('requires supporting tallies and promotes only safe current pointers', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-promotion', 'digest-promotion').run();
    const accepted = (revision: number, snapshot: string) => env.DB.prepare(
      'INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)'
    ).bind('merchant-promotion', 'scope', revision, 'category-a', 'accepted', 'policy', snapshot).run();
    await expect(accepted(1, '{}')).rejects.toThrow();
    await expect(accepted(1, '{"other":5}')).rejects.toThrow();
    await expect(accepted(1, '{"category-a":0}')).rejects.toThrow();
    await accepted(1, '{"category-a":5}');
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-promotion', 'scope', 1).run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-promotion', 'scope', 2, 'category-a', 'verified', 1, 'evidence').run();
    await env.DB.prepare('UPDATE current_mappings SET revision = 2 WHERE merchant_id = ?').bind('merchant-promotion').run();
    await accepted(3, '{"category-a":6}');
    await env.DB.prepare('UPDATE current_mappings SET revision = 2 WHERE merchant_id = ?').bind('merchant-promotion').run();
    await expect(env.DB.prepare('DELETE FROM current_mappings WHERE merchant_id = ?').bind('merchant-promotion').run()).rejects.toThrow();
    await expect(env.DB.prepare('UPDATE current_mappings SET scope = ? WHERE merchant_id = ?').bind('other', 'merchant-promotion').run()).rejects.toThrow();
    await expect(env.DB.prepare('UPDATE current_mappings SET revision = 3 WHERE merchant_id = ?').bind('merchant-promotion').run()).rejects.toThrow();
    await expect(env.DB.prepare('INSERT OR REPLACE INTO current_mappings VALUES (?, ?, ?)').bind('merchant-promotion', 'scope', 3).run()).rejects.toThrow();
    await env.DB.prepare('INSERT INTO verification_decisions (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)').bind('promotion-revoke', 'merchant-promotion', 'scope', 2, 'revoked').run();
    await expect(env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-promotion', 'scope', 1).run()).rejects.toThrow();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-promotion', 'scope', 3).run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-promotion', 'scope', 4, 'category-a', 'verified', 3, 'evidence').run();
    await env.DB.prepare('UPDATE current_mappings SET revision = 4 WHERE merchant_id = ?').bind('merchant-promotion').run();
    expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('merchant-promotion').first<{revision: number}>())?.revision).toBe(4);
  });

  it('permits verification of current accepted evidence despite a newer pending revision', async () => {
    await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind('merchant-pending', 'digest-pending').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-pending', 'scope', 1, 'category-a', 'accepted', 'policy', '{"category-a":5}').run();
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)').bind('merchant-pending', 'scope', 1).run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state) VALUES (?, ?, ?, ?, ?)')
      .bind('merchant-pending', 'scope', 2, 'category-a', 'pending').run();
    await env.DB.prepare('INSERT INTO mapping_revisions (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind('merchant-pending', 'scope', 3, 'category-a', 'verified', 1, 'evidence').run();
    await env.DB.prepare('UPDATE current_mappings SET revision = ? WHERE merchant_id = ?').bind(3, 'merchant-pending').run();
    expect((await env.DB.prepare('SELECT revision FROM current_mappings WHERE merchant_id = ?').bind('merchant-pending').first<{revision: number}>())?.revision).toBe(3);
  });
});
