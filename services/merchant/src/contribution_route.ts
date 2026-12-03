import {
  contributionRequestHash,
  parseContributionEnvelope,
  type ContributionEnvelope,
} from './contribution_envelope';
import { validatePlayIntegrityVerdict, type IntegrityPolicy } from './play_integrity';
import { decodePlayIntegrityToken } from './play_integrity_decode';

type ContributionWrite = {
  digest: string;
  categoryId: string;
  requestId: string;
  requestHash: string;
};

type ContributionCommit =
  | { status: 'recorded'; receipt: string }
  | { status: 'conflict' | 'suppressed' | 'unavailable' };

export type ContributionDependencies = {
  enabled: boolean;
  builtInCategoryIds: ReadonlySet<string>;
  policy: IntegrityPolicy;
  nowMillis: () => number;
  isAdmittedMerchant: (digest: string) => Promise<boolean>;
  reserveVerification: (digest: string) => Promise<boolean>;
  accessToken: (signal: AbortSignal) => Promise<string>;
  fetcher: (url: string, init: RequestInit) => Promise<Response>;
  commit: (input: ContributionWrite) => Promise<ContributionCommit>;
};

// Includes the escaped token and the bounded metadata in app-generated JSON.
const maxBodyBytes = 36 * 1024;
export const merchantContributionPath = '/v1/merchants/contribute';
const maxReceiptLength = 4_096;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const headers = { 'Cache-Control': 'no-store', 'Content-Type': 'application/json' };

const error = (status: number, message: string) =>
  new Response(JSON.stringify({ error: message }), { status, headers });

export async function handleMerchantContribution(
  request: Request,
  deps?: ContributionDependencies,
): Promise<Response> {
  if (!deps?.enabled) return error(404, 'not found');
  if (deps.builtInCategoryIds.size === 0 ||
      deps.builtInCategoryIds.size > 1_000) {
    return error(503, 'unavailable');
  }

  const url = new URL(request.url);
  if (url.pathname !== merchantContributionPath) return error(404, 'not found');
  const contentType = request.headers.get('Content-Type')?.trim() ?? '';
  const contentLength = request.headers.get('Content-Length');
  if (request.method !== 'POST' || url.search || request.body === null || request.bodyUsed ||
      !/^application\/json(?:\s*;\s*charset\s*=\s*utf-8)?$/i.test(contentType) ||
      (contentLength !== null && (!/^\d{1,5}$/.test(contentLength) ||
        Number(contentLength) > maxBodyBytes))) {
    return error(400, 'invalid request');
  }

  const envelope = await readEnvelope(request.body);
  if (envelope === null || !deps.builtInCategoryIds.has(envelope.categoryId)) {
    return error(400, 'invalid request');
  }

  try {
    if (!await deps.isAdmittedMerchant(envelope.merchantDigest)) {
      return error(404, 'not found');
    }
    if (!await deps.reserveVerification(envelope.merchantDigest)) {
      return error(429, 'verification limit reached');
    }

    const requestHash = await contributionRequestHash(envelope);
    const decoded = await decodePlayIntegrityToken({
      packageName: deps.policy.packageName,
      integrityToken: envelope.integrityToken,
      accessToken: deps.accessToken,
      fetcher: deps.fetcher,
    });
    if (!decoded.ok) return error(503, 'unavailable');
    const now = deps.nowMillis();
    if (!Number.isSafeInteger(now) || now <= 0) {
      return error(503, 'unavailable');
    }
    if (!validatePlayIntegrityVerdict(decoded.decoded, requestHash, now, deps.policy).accepted) {
      return error(403, 'contribution not verified');
    }

    const result = await deps.commit({
      digest: envelope.merchantDigest,
      categoryId: envelope.categoryId,
      requestId: envelope.requestId,
      requestHash,
    });
    if (result.status === 'conflict') return error(409, 'request conflict');
    if (result.status === 'suppressed') return error(404, 'not found');
    if (result.status !== 'recorded' || !isPublicReceipt(result.receipt, deps.builtInCategoryIds)) {
      return error(503, 'unavailable');
    }
    return new Response(result.receipt, { status: 200, headers });
  } catch {
    return error(503, 'unavailable');
  }
}

async function readEnvelope(
  body: ReadableStream<Uint8Array>,
): Promise<ContributionEnvelope | null> {
  const reader = body.getReader();
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let size = 0;
  let json = '';
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      size += chunk.value.byteLength;
      if (size > maxBodyBytes) {
        void reader.cancel().catch(() => {});
        return null;
      }
      json += decoder.decode(chunk.value, { stream: true });
    }
    return parseContributionEnvelope(JSON.parse(json + decoder.decode()));
  } catch {
    void reader.cancel().catch(() => {});
    return null;
  } finally {
    reader.releaseLock();
  }
}

function isPublicReceipt(receipt: string, builtInCategoryIds: ReadonlySet<string>): boolean {
  if (typeof receipt !== 'string' || receipt.length > maxReceiptLength) return false;
  const parsed: unknown = JSON.parse(receipt);
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return false;
  const row = parsed as Record<string, unknown>;
  const allowedKeys = new Set(['status', 'categoryId', 'revision', 'conflictCategoryId']);
  const keys = Object.keys(row);
  if (keys.some((key) => !allowedKeys.has(key))) return false;
  // All permitted field strings are compact ASCII. This also rejects duplicate
  // JSON keys before returning the original stored receipt bytes.
  if (JSON.stringify(row) !== receipt.replace(/[ \t\r\n]/g, '')) return false;
  if (row.status === 'pending') return keys.length === 1;
  if ((row.status !== 'accepted' && row.status !== 'verified') ||
      typeof row.categoryId !== 'string' || !uuidPattern.test(row.categoryId) ||
      !builtInCategoryIds.has(row.categoryId) ||
      typeof row.revision !== 'number' || !Number.isSafeInteger(row.revision) || row.revision <= 0) {
    return false;
  }
  return !Object.hasOwn(row, 'conflictCategoryId') ||
    (row.status === 'verified' && typeof row.conflictCategoryId === 'string' &&
      uuidPattern.test(row.conflictCategoryId) &&
      builtInCategoryIds.has(row.conflictCategoryId));
}
