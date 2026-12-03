import { env, applyD1Migrations } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';

import { contributionRequestHash, type ContributionEnvelope } from '../src/contribution_envelope';
import { setSuppression } from '../src/suppression';
import { createMerchantWorker, type MerchantWriteConfiguration } from '../src/worker_binding';

const endpoint = 'https://example.invalid/v1/merchants/contribute';
const categoryId = '11111111-1111-4111-8111-111111111111';
const otherCategory = '22222222-2222-4222-8222-222222222222';
const signer = 'A'.repeat(43);
const now = 1_900_000_000_000;

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
});

it('requires explicit configuration and preserves read-only lookup', async () => {
  const worker = createMerchantWorker();
  const envelope = contribution('a'.repeat(64), 'disabled');
  const disabled = await worker.fetch(request(envelope), env);
  expect(disabled.status).toBe(404);
  const miss = await worker.fetch(new Request(
    'https://example.invalid/v1/merchants/lookup',
    { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: envelope.merchantDigest },
  ), env);
  expect(miss.status).toBe(404);
  expect(miss.headers.get('Cache-Control')).toBe('no-store');
});

it('rejects invalid write policy, allowlist and budgets before verification', async () => {
  const { config, tokens } = await fakeVerification([]);
  for (const invalid of [
    { ...config, builtInCategoryIds: new Set(['synthetic-private-label']) },
    { ...config, limits: { global: 0, merchant: 1 } },
    { ...config, providerDailyCapacity: 0 },
    { ...config, providerDailyCapacity: Number.NaN },
    { ...config, providerDailyCapacity: 20, limits: { global: 7, merchant: 1 } },
    { ...config, providerDailyCapacity: 10000, limits: { global: 1001, merchant: 1 } },
    { ...config, limits: { global: 10, merchant: 11 } },
    { ...config, policy: { ...config.policy, maxAgeMillis: 300001 } },
    { ...config, policy: { ...config.policy, maxAgeMillis: 0 } },
    { ...config, policy: { ...config.policy, maxFutureSkewMillis: 30001 } },
    { ...config, policy: { ...config.policy, allowedSignersByVersion: {} } },
  ]) {
    expect(() => createMerchantWorker(invalid)).toThrow('Invalid merchant write configuration');
  }
  const missingCapacity = { ...config };
  Reflect.deleteProperty(missingCapacity, 'providerDailyCapacity');
  expect(() => createMerchantWorker(missingCapacity)).toThrow('Invalid merchant write configuration');
  expect(tokens).toEqual([]);
  expect(() => createMerchantWorker({ ...config, providerDailyCapacity: 20, limits: { global: 6, merchant: 6 },
    policy: { ...config.policy, maxAgeMillis: 300000, maxFutureSkewMillis: 30000 } })).not.toThrow();
});

it('binds D1 admission, budget, and exact atomic contribution with fresh attestations', async () => {
  const digest = 'b'.repeat(64);
  const original = contribution(digest, 'bound-receipt');
  const changed = { ...original, categoryId: otherCategory, integrityToken: 'new-payload' };
  const exact = { ...original, integrityToken: 'fresh-exact' };
  const blocked = { ...original, requestId: 'blocked-receipt', integrityToken: 'blocked-token' };
  const verification = await fakeVerification([original, changed, exact, blocked]);
  await addMerchant('bound-merchant', digest, 'single');
  const worker = createMerchantWorker(verification.config);

  const first = await worker.fetch(request(original), env);
  expect(first.status).toBe(200);
  const receipt = await first.text();
  expect(JSON.parse(receipt)).toEqual({ status: 'pending' });

  const conflict = await worker.fetch(request(changed), env);
  expect(conflict.status).toBe(409);
  expect(await conflict.text()).toBe('{"error":"request conflict"}');

  await setSuppression(env.DB, {
    merchantId: 'bound-merchant', scope: 'bound-merchant', categoryId,
  }, 'suppress');
  const retained = await worker.fetch(request(exact), env);
  expect(retained.status).toBe(200);
  expect(await retained.text()).toBe(receipt);
  const denied = await worker.fetch(request(blocked), env);
  expect(denied.status).toBe(404);
  expect(await denied.text()).toBe('{"error":"not found"}');
  expect(verification.tokens).toEqual([
    original.integrityToken, changed.integrityToken, exact.integrityToken, blocked.integrityToken,
  ]);
  expect(await env.DB.prepare('SELECT count AS n FROM tallies WHERE merchant_id = ?')
    .bind('bound-merchant').first('n')).toBe(1);
  expect(await env.DB.prepare('SELECT count FROM verification_budget WHERE key = ?')
    .bind('merchant:bound-merchant').first('count')).toBe(4);
});

it('rejects unregistered and multi merchants before verification and enforces budget', async () => {
  const known = contribution('c'.repeat(64), 'budget-one');
  const second = { ...known, requestId: 'budget-two' };
  const verification = await fakeVerification([known]);
  const worker = createMerchantWorker({ ...verification.config, limits: { global: 20, merchant: 1 } });
  await addMerchant('bound-budget', known.merchantDigest, 'single');
  await addMerchant('bound-multi', 'd'.repeat(64), 'multi');
  await addMerchant('bound-unregistered', 'e'.repeat(64), null);
  for (const digest of ['d'.repeat(64), 'e'.repeat(64), 'f'.repeat(64)]) {
    expect((await worker.fetch(request(contribution(digest, 'not-admitted')), env)).status).toBe(404);
  }
  expect(verification.tokens).toEqual([]);
  expect((await worker.fetch(request(known), env)).status).toBe(200);
  expect((await worker.fetch(request(second), env)).status).toBe(429);
  expect(verification.tokens).toEqual([known.integrityToken]);
});

it('serves the newly accepted mapping immediately after five distinct attested reports', async () => {
  const digest = '9'.repeat(64);
  const reports = Array.from({ length: 5 }, (_, index) => ({
    ...contribution(digest, `00000000-0000-4000-8000-00000000000${index + 1}`),
    integrityToken: `fresh-report-${index + 1}`,
  }));
  const verification = await fakeVerification(reports);
  await addMerchant('realtime-consensus', digest, 'single');
  const worker = createMerchantWorker(verification.config);
  for (const report of reports) expect((await worker.fetch(request(report), env)).status).toBe(200);
  const response = await worker.fetch(new Request('https://example.invalid/v1/merchants/lookup', {
    method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: digest,
  }), env);
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ categoryId, status: 'accepted', revision: 1 });
  expect(verification.tokens).toEqual(reports.map((report) => report.integrityToken));
  expect(await env.DB.prepare('SELECT count FROM tallies WHERE merchant_id = ?').bind('realtime-consensus').first('count')).toBe(5);
});

function request(envelope: ContributionEnvelope) {
  return new Request(endpoint, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(envelope),
  });
}

function contribution(digest: string, requestId: string): ContributionEnvelope {
  return {
    action: 'merchant-correction', schemaVersion: 1,
    requestId, merchantDigest: digest, categoryId, integrityToken: 'initial-synthetic-token',
  };
}

async function addMerchant(id: string, digest: string, mode: 'single' | 'multi' | null) {
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)').bind(id, digest).run();
  if (mode !== null) {
    await env.DB.prepare('INSERT INTO merchant_registry_metadata VALUES (?, 1, ?)')
      .bind(id, mode).run();
  }
}

async function fakeVerification(envelopes: ContributionEnvelope[]) {
  const tokens: string[] = [];
  const hashes = new Map(await Promise.all(envelopes.map(async (envelope) =>
    [envelope.integrityToken, await contributionRequestHash(envelope)] as const,
  )));
  const policy = {
    packageName: 'example.expense', allowedSignersByVersion: { '8': [signer] },
    maxAgeMillis: 30_000, maxFutureSkewMillis: 1_000,
  };
  const config: MerchantWriteConfiguration = {
    enabled: true,
    builtInCategoryIds: new Set([categoryId, otherCategory]),
    limits: { global: 20, merchant: 8 },
    providerDailyCapacity: 100,
    policy,
    nowMillis: () => now,
    accessToken: async () => 'synthetic-credential',
    fetcher: async (_url, init) => {
      const { integrityToken } = JSON.parse(String(init.body)) as { integrityToken: string };
      tokens.push(integrityToken);
      const requestHash = hashes.get(integrityToken);
      return Response.json({ tokenPayloadExternal: {
        requestDetails: {
          requestPackageName: policy.packageName, requestHash, timestampMillis: String(now),
        },
        appIntegrity: {
          appRecognitionVerdict: 'PLAY_RECOGNIZED', packageName: policy.packageName,
          versionCode: '8', certificateSha256Digest: [signer],
        },
        deviceIntegrity: { deviceRecognitionVerdict: ['MEETS_DEVICE_INTEGRITY'] },
        accountDetails: { appLicensingVerdict: 'LICENSED' },
      } });
    },
  };
  return { config, tokens };
}
