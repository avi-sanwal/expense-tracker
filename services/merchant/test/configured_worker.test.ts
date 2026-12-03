import { applyD1Migrations, env } from 'cloudflare:test';
import { beforeAll, expect, it } from 'vitest';

import { contributionRequestHash, type ContributionEnvelope } from '../src/contribution_envelope';
import {
  createConfiguredMerchantEntry, type ConfiguredMerchantEnvironment,
} from '../src/configured_worker';

const endpoint = 'https://example.invalid/v1/merchants/contribute';
const categoryId = '11111111-1111-4111-8111-111111111111';
const now = 1_900_000_000_000;
const envelope: ContributionEnvelope = {
  action: 'merchant-correction', schemaVersion: 1, requestId: 'synthetic-key-receipt',
  merchantDigest: 'a'.repeat(64), categoryId, integrityToken: 'synthetic-integrity-token',
};
const policy = {
  packageName: 'example.expense',
  allowedSignersByVersion: { '1': ['A'.repeat(43)] },
  maxAgeMillis: 30_000,
  maxFutureSkewMillis: 1_000,
};
const config = {
  enabled: true,
  builtInCategoryIds: [categoryId],
  policy,
  limits: { global: 10, merchant: 3 },
  providerDailyCapacity: 50,
};

beforeAll(async () => {
  await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
});

it('never calls provider or reserves quota for disabled or invalid setup', async () => {
  const calls: string[] = [];
  const worker = createConfiguredMerchantEntry({
    fetcher: async (url) => { calls.push(url); throw new Error('Unexpected provider call'); },
    nowMillis: () => now,
  });
  for (const [bindings, status] of [
    [{}, 404],
    [{ MERCHANT_WRITE_CONFIGURATION: '{"enabled":false}' }, 404],
    [{ MERCHANT_WRITE_CONFIGURATION: 'invalid synthetic config' }, 503],
    [{ MERCHANT_WRITE_CONFIGURATION: JSON.stringify(config) }, 503],
    [{
      DB: env.DB, MERCHANT_WRITE_CONFIGURATION: JSON.stringify(config),
      MERCHANT_OAUTH_ISSUER: 'example@example.invalid',
      MERCHANT_OAUTH_PKCS8: '-----BEGIN PRIVATE KEY-----\nYWJj\n-----END PRIVATE KEY-----',
    }, 503],
    [{
      DB: env.DB,
      MERCHANT_WRITE_CONFIGURATION: JSON.stringify({ ...config, providerDailyCapacity: 1 }),
      MERCHANT_OAUTH_ISSUER: 'example@example.invalid',
      MERCHANT_OAUTH_PKCS8: 'synthetic-key-text',
    }, 503],
  ] as const) {
    const reply = await worker.fetch(request(envelope), bindings);
    expect(reply.status).toBe(status);
    expect(reply.headers.get('Cache-Control')).toBe('no-store');
    expect(await reply.text()).toBe(status === 404
      ? '{"error":"not found"}' : '{"error":"unavailable"}');
  }
  expect(calls).toEqual([]);
  expect(await count('verification_budget')).toBe(0);
  expect(await count('receipts')).toBe(0);
});

it('uses a generated signer with fake OAuth and integrity, then replaces stale configuration', async () => {
  await env.DB.prepare('INSERT INTO merchants VALUES (?, ?)')
    .bind('synthetic-bound', envelope.merchantDigest).run();
  await env.DB.prepare('INSERT INTO merchant_registry_metadata VALUES (?, 1, ?)')
    .bind('synthetic-bound', 'single').run();
  const expectedHash = await contributionRequestHash(envelope);
  const calls: string[] = [];
  const worker = createConfiguredMerchantEntry({
    nowMillis: () => now,
    fetcher: async (url, init) => {
      calls.push(url);
      if (url === 'https://oauth2.googleapis.com/token') {
        const assertion = new URLSearchParams(String(init.body)).get('assertion');
        expect(assertion?.split('.')).toHaveLength(3);
        return Response.json({ access_token: 'synthetic-oauth-token', token_type: 'Bearer', expires_in: 3600 });
      }
      expect(new Headers(init.headers).get('Authorization')).toBe('Bearer synthetic-oauth-token');
      return Response.json({ tokenPayloadExternal: {
        requestDetails: {
          requestPackageName: policy.packageName, requestHash: expectedHash, timestampMillis: String(now),
        },
        appIntegrity: {
          appRecognitionVerdict: 'PLAY_RECOGNIZED', packageName: policy.packageName,
          versionCode: '1', certificateSha256Digest: policy.allowedSignersByVersion['1'],
        },
        deviceIntegrity: { deviceRecognitionVerdict: ['MEETS_DEVICE_INTEGRITY'] },
        accountDetails: { appLicensingVerdict: 'LICENSED' },
      } });
    },
  });
  const bindings: ConfiguredMerchantEnvironment = {
    DB: env.DB,
    MERCHANT_WRITE_CONFIGURATION: JSON.stringify(config),
    MERCHANT_OAUTH_ISSUER: 'example@example.invalid',
    MERCHANT_OAUTH_PKCS8: await testKey(),
  };
  const response = await worker.fetch(request(envelope), bindings);
  expect(response.status).toBe(200);
  const receipt = await response.text();
  const retry = await worker.fetch(request({ ...envelope, integrityToken: 'fresh-token' }), bindings);
  expect(retry.status).toBe(200);
  expect(await retry.text()).toBe(receipt);
  expect(calls).toHaveLength(3);
  expect(calls.filter((url) => url === 'https://oauth2.googleapis.com/token')).toHaveLength(1);
  expect(await count('receipts')).toBe(1);

  bindings.MERCHANT_OAUTH_PKCS8 = 'invalid replacement key';
  const rejected = await worker.fetch(request(envelope), bindings);
  expect(rejected.status).toBe(503);
  expect(await rejected.text()).toBe('{"error":"unavailable"}');
  expect(calls).toHaveLength(3);
  expect(await count('receipts')).toBe(1);
});

function request(value: ContributionEnvelope) {
  return new Request(endpoint, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(value),
  });
}

async function count(table: 'verification_budget' | 'receipts') {
  return env.DB.prepare(`SELECT count(*) AS n FROM ${table}`).first('n');
}

async function testKey(): Promise<string> {
  const keys = await crypto.subtle.generateKey({
    name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048,
    publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256',
  }, true, ['sign', 'verify']);
  const key = new Uint8Array(await crypto.subtle.exportKey('pkcs8', keys.privateKey));
  return '-----BEGIN PRIVATE KEY-----\n' +
    btoa(String.fromCharCode(...key)) + '\n-----END PRIVATE KEY-----';
}
