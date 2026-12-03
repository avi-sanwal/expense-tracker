import { expect, it } from 'vitest';

import {
  handleMerchantContribution,
  type ContributionDependencies,
} from '../src/contribution_route';
import { contributionRequestHash, type ContributionEnvelope } from '../src/contribution_envelope';

const endpoint = 'https://example.invalid/v1/merchants/contribute';
const now = 1_900_000_000_000;
const signer = 'A'.repeat(43);
const category = '11111111-1111-4111-8111-111111111111';
const otherCategory = '22222222-2222-4222-8222-222222222222';
const envelope: ContributionEnvelope = {
  action: 'merchant-correction',
  schemaVersion: 1,
  requestId: 'synthetic-receipt',
  merchantDigest: 'a'.repeat(64),
  categoryId: category,
  integrityToken: 'synthetic-token',
};
const storedReceipt = '{ "status": "pending" }';

function request(body: unknown = envelope) {
  return new Request(endpoint, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
}

async function dependencies() {
  const calls: string[] = [];
  const commits: Parameters<ContributionDependencies['commit']>[0][] = [];
  const hash = await contributionRequestHash(envelope);
  const policy = {
    packageName: 'example.expense',
    allowedSignersByVersion: { '8': [signer] },
    maxAgeMillis: 30_000,
    maxFutureSkewMillis: 1_000,
  };
  const verdict = { tokenPayloadExternal: {
    requestDetails: {
      requestPackageName: policy.packageName, requestHash: hash, timestampMillis: String(now),
    },
    appIntegrity: {
      appRecognitionVerdict: 'PLAY_RECOGNIZED', packageName: policy.packageName,
      versionCode: '8', certificateSha256Digest: [signer],
    },
    deviceIntegrity: { deviceRecognitionVerdict: ['MEETS_DEVICE_INTEGRITY'] },
    accountDetails: { appLicensingVerdict: 'LICENSED' },
  } };
  const deps: ContributionDependencies = {
    enabled: true,
    builtInCategoryIds: new Set([category, otherCategory]),
    policy,
    nowMillis: () => now,
    isAdmittedMerchant: async () => { calls.push('registry'); return true; },
    reserveVerification: async () => { calls.push('budget'); return true; },
    accessToken: async () => { calls.push('credential'); return 'synthetic-credential'; },
    fetcher: async () => { calls.push('decode'); return Response.json(verdict); },
    commit: async (input) => {
      calls.push('commit');
      commits.push(input);
      return { status: 'recorded', receipt: storedReceipt };
    },
  };
  return { calls, commits, deps, hash, verdict };
}

it('leaves the route disabled without explicit dependencies or enablement', async () => {
  const { deps, calls } = await dependencies();
  expect((await handleMerchantContribution(request())).status).toBe(404);
  expect((await handleMerchantContribution(request(), { ...deps, enabled: false })).status).toBe(404);
  expect(calls).toEqual([]);
});

it('stops invalid envelopes, unknown merchants and exhausted verification budget early', async () => {
  const { deps, calls } = await dependencies();
  for (const invalid of [
    request({ ...envelope, privateNote: 'synthetic-private-note' }),
    request({ ...envelope, integrityToken: 't'.repeat(17_000) }),
    request({ ...envelope, integrityToken: 't'.repeat(40_000) }),
    request({ ...envelope, categoryId: '33333333-3333-4333-8333-333333333333' }),
  ]) {
    const response = await handleMerchantContribution(invalid, deps);
    expect(response.status).toBe(400);
    expect(await response.text()).toBe('{"error":"invalid request"}');
  }
  expect(calls).toEqual([]);
  expect((await handleMerchantContribution(request(), {
    ...deps, isAdmittedMerchant: async () => false,
  })).status).toBe(404);
  expect(calls).toEqual([]);
  const response = await handleMerchantContribution(request(), {
    ...deps, reserveVerification: async () => false,
  });
  expect(response.status).toBe(429);
  expect(calls).toEqual(['registry']);
});

it('verifies every exact retry and returns the exact safe stored receipt bytes', async () => {
  const { deps, calls, commits, hash } = await dependencies();
  const first = await handleMerchantContribution(request(), deps);
  const retry = await handleMerchantContribution(request({ ...envelope, integrityToken: 'fresh-token' }), deps);
  for (const response of [first, retry]) {
    expect(response.status).toBe(200);
    expect(response.headers.get('Cache-Control')).toBe('no-store');
    expect(await response.text()).toBe(storedReceipt);
  }
  expect(calls).toEqual([
    'registry', 'budget', 'credential', 'decode', 'commit',
    'registry', 'budget', 'credential', 'decode', 'commit',
  ]);
  expect(commits).toEqual(Array.from({ length: 2 }, () => ({
    digest: envelope.merchantDigest, categoryId: category, requestId: envelope.requestId,
    requestHash: hash,
  })));
});

it('rejects mismatched, expired and unverified provider responses before persistence', async () => {
  const { deps, commits, verdict } = await dependencies();
  for (const decoded of [
    { tokenPayloadExternal: { ...verdict.tokenPayloadExternal, requestDetails: {
      ...verdict.tokenPayloadExternal.requestDetails, requestHash: 'changed',
    } } },
    { tokenPayloadExternal: { ...verdict.tokenPayloadExternal, requestDetails: {
      ...verdict.tokenPayloadExternal.requestDetails, timestampMillis: String(now - 30_001),
    } } },
    { tokenPayloadExternal: { ...verdict.tokenPayloadExternal, accountDetails: {} } },
  ]) {
    const result = await handleMerchantContribution(request(), {
      ...deps, fetcher: async () => Response.json(decoded),
    });
    expect(result.status).toBe(403);
    expect(await result.text()).toBe('{"error":"contribution not verified"}');
  }
  const unavailable = await handleMerchantContribution(request(), {
    ...deps, fetcher: async () => { throw new Error('synthetic-provider-detail'); },
  });
  expect(unavailable.status).toBe(503);
  expect(await unavailable.text()).toBe('{"error":"unavailable"}');
  expect(commits).toEqual([]);
});

it('maps typed conflicts and validates receipt fields without leaking diagnostics', async () => {
  const { deps } = await dependencies();
  const conflict = await handleMerchantContribution(request(), {
    ...deps, commit: async () => ({ status: 'conflict' }),
  });
  expect(conflict.status).toBe(409);
  expect(await conflict.text()).toBe('{"error":"request conflict"}');
  const current = JSON.stringify({ status: 'verified', categoryId: category,
    revision: 3, conflictCategoryId: otherCategory });
  const verified = await handleMerchantContribution(request(), {
    ...deps, commit: async () => ({ status: 'recorded', receipt: current }),
  });
  expect(verified.status).toBe(200);
  expect(await verified.text()).toBe(current);
  for (const receipt of [
    '{"status":"pending","internalNote":"synthetic-private-note"}',
    '{"status":"synthetic-private-note","status":"pending"}',
    '{"status":"accepted","categoryId":"synthetic-private-note","revision":1}',
  ]) {
    const unsafe = await handleMerchantContribution(request(), {
      ...deps, commit: async () => ({ status: 'recorded', receipt }),
    });
    expect(unsafe.status).toBe(503);
    expect(await unsafe.text()).toBe('{"error":"unavailable"}');
  }
});
