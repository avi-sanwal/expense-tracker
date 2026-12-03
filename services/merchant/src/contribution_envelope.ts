export type ContributionEnvelope = Readonly<{
  action: 'merchant-correction';
  schemaVersion: 1;
  requestId: string;
  merchantDigest: string;
  categoryId: string;
  integrityToken: string;
}>;

export function parseContributionEnvelope(input: unknown): ContributionEnvelope {
  const invalid = () => { throw new Error('Invalid contribution envelope'); };
  if (input === null || typeof input !== 'object' || Array.isArray(input)) return invalid();
  const fields = Object.fromEntries(Object.entries(input));
  const keys = ['action', 'schemaVersion', 'requestId', 'merchantDigest', 'categoryId', 'integrityToken'];
  if (Object.keys(fields).length !== keys.length || keys.some((key) => !Object.hasOwn(fields, key)) ||
      fields.action !== 'merchant-correction' || fields.schemaVersion !== 1 ||
      typeof fields.requestId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(fields.requestId) ||
      typeof fields.merchantDigest !== 'string' || !/^[0-9a-f]{64}$/.test(fields.merchantDigest) ||
      typeof fields.categoryId !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(fields.categoryId) ||
      typeof fields.integrityToken !== 'string' || !/^[\x21-\x7e]{1,16384}$/.test(fields.integrityToken)) return invalid();
  return { action: 'merchant-correction', schemaVersion: 1, requestId: fields.requestId,
    merchantDigest: fields.merchantDigest, categoryId: fields.categoryId, integrityToken: fields.integrityToken };
}

export async function contributionRequestHash(envelope: ContributionEnvelope): Promise<string> {
  const canonical = `expense-log:merchant-correction:v1\n${envelope.requestId}\n${envelope.merchantDigest}\n${envelope.categoryId}`;
  const bytes = new TextEncoder().encode(canonical);
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)),
    (byte) => byte.toString(16).padStart(2, '0')).join('');
}
