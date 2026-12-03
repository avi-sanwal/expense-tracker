import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';

import { exportVerifiedMerchantMappings } from '../src/bundle_export';

const category = '11111111-1111-4111-8111-111111111111';
const unlisted = '22222222-2222-4222-8222-222222222222';
const allowedCategories = new Set([category]);

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
});

it('exports only deterministic public fields from current eligible verified mappings', async () => {
  await addMerchant('second-verified', 'c');
  await addCurrent('second-verified');
  await addMerchant('first-verified', 'a');
  await addCurrent('first-verified');
  await addMerchant('accepted', 'b');
  await addCurrent('accepted', { verified: false });
  await addMerchant('revoked', 'd');
  await addCurrent('revoked');
  await env.DB.prepare(`INSERT INTO verification_decisions
    (id, merchant_id, scope, revision, decision) VALUES (?, ?, ?, ?, ?)`)
    .bind('fixture-revocation', 'revoked', 'revoked', 2, 'revoked').run();
  await addMerchant('outside-catalog', 'e');
  await addCurrent('outside-catalog', { categoryId: unlisted });
  await addMerchant('future-context', 'f');
  await addCurrent('future-context', { scope: 'future-context:delivery' });
  await addMerchant('ambiguous', '8');
  await addCurrent('ambiguous');
  await addCurrent('ambiguous', { scope: 'ambiguous:delivery', verified: false });
  await addMerchant('verified-history', '9');
  await addCurrent('verified-history', { current: false });

  const before = await tableCounts();
  const expected = [
    { merchantId: 'first-verified', digest: 'a'.repeat(64),
      scope: 'first-verified', categoryId: category, revision: 2 },
    { merchantId: 'second-verified', digest: 'c'.repeat(64),
      scope: 'second-verified', categoryId: category, revision: 2 },
  ];
  expect(await exportVerifiedMerchantMappings(env.DB, allowedCategories)).toEqual(expected);
  expect(await exportVerifiedMerchantMappings(env.DB, allowedCategories)).toEqual(expected);
  expect(await exportVerifiedMerchantMappings(env.DB, new Set())).toEqual([]);
  expect(await tableCounts()).toEqual(before);
});

async function addMerchant(id: string, digestCharacter: string) {
  await env.DB.prepare('INSERT INTO merchants (id, digest) VALUES (?, ?)')
    .bind(id, digestCharacter.repeat(64)).run();
}

async function addCurrent(merchantId: string, {
  scope = merchantId, categoryId = category, verified = true, current = true,
} = {}) {
  if (verified) {
    await env.DB.prepare(`INSERT INTO mapping_revisions
      (merchant_id, scope, revision, category_id, state)
      VALUES (?, ?, 1, ?, 'pending')`).bind(merchantId, scope, categoryId).run();
    await env.DB.prepare(`INSERT INTO mapping_revisions
      (merchant_id, scope, revision, category_id, state, candidate_revision, evidence_reference)
      VALUES (?, ?, 2, ?, 'verified', 1, 'synthetic-evidence')`)
      .bind(merchantId, scope, categoryId).run();
  } else {
    await env.DB.prepare(`INSERT INTO mapping_revisions
      (merchant_id, scope, revision, category_id, state, policy_version, tally_snapshot)
      VALUES (?, ?, 1, ?, 'accepted', 'synthetic-policy', ?)`)
      .bind(merchantId, scope, categoryId, JSON.stringify({ [categoryId]: 5 })).run();
  }
  if (current) {
    await env.DB.prepare('INSERT INTO current_mappings VALUES (?, ?, ?)')
      .bind(merchantId, scope, verified ? 2 : 1).run();
  }
}

async function tableCounts() {
  const tables = ['merchants', 'mapping_revisions', 'current_mappings',
    'verification_decisions', 'receipts', 'tallies'];
  return Promise.all(tables.map((table) =>
    env.DB.prepare(`SELECT count(*) AS n FROM ${table}`).first(),
  ));
}
