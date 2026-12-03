import { expect, it } from 'vitest';
import { parseContributionEnvelope, contributionRequestHash } from '../src/contribution_envelope';

const sample = () => ({ action: 'merchant-correction', schemaVersion: 1, requestId: 'request_1', merchantDigest: '0123456789abcdef'.repeat(4), categoryId: '11111111-1111-4111-8111-111111111111', integrityToken: 'opaque.token' });

it('hashes the fixed ASCII canonical fields, excluding the token', async () => {
  const envelope = parseContributionEnvelope(sample());
  expect(await contributionRequestHash(envelope)).toBe('65168c5fd1e4185d540e9626219c60788d95aaf9004a9d642d94107330f2b323');
  expect(await contributionRequestHash(parseContributionEnvelope({ ...sample(), integrityToken: 'another-token' }))).toBe(await contributionRequestHash(envelope));
  expect(await contributionRequestHash(parseContributionEnvelope({ ...sample(), requestId: 'request_2' }))).not.toBe(await contributionRequestHash(envelope));
  expect(await contributionRequestHash(parseContributionEnvelope({ ...sample(), merchantDigest: 'f'.repeat(64) }))).not.toBe(await contributionRequestHash(envelope));
  expect(await contributionRequestHash(parseContributionEnvelope({ ...sample(), categoryId: '22222222-2222-4222-8222-222222222222' }))).not.toBe(await contributionRequestHash(envelope));
  expect(parseContributionEnvelope({ ...sample(), requestId: 'a'.repeat(128), integrityToken: 'x'.repeat(16384) }).requestId).toHaveLength(128);
});

it('rejects unexpected, invalid, and oversized fields with one coarse error', () => {
  const inputs: unknown[] = [null, { ...sample(), transaction: 'private' }, { ...sample(), action: 'other' }, { ...sample(), schemaVersion: 2 },
    { ...sample(), requestId: 'x\ny' }, { ...sample(), requestId: 'a'.repeat(129) }, { ...sample(), merchantDigest: 'A'.repeat(64) },
    { ...sample(), categoryId: 'private' }, { ...sample(), integrityToken: '' }, { ...sample(), integrityToken: 'x y' },
    { ...sample(), integrityToken: 'x'.repeat(16385) }];
  for (const input of inputs) expect(() => parseContributionEnvelope(input)).toThrow('Invalid contribution envelope');
});
