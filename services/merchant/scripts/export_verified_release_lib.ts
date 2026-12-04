import { verifiedMerchantExportSql, validateVerifiedMerchantMappings, type VerifiedMerchantMapping } from '../src/bundle_export.ts';
import { validatePublicRegistry } from '../src/registry.ts';

type Settings = { accountId: string; databaseId: string; token: string };
type Fetcher = (url: string, init: RequestInit) => Promise<Response>;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const object = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === 'object' && !Array.isArray(value);

async function readResponse(response: Response): Promise<unknown> {
  if (!response.ok || response.redirected || !response.body) throw new Error();
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      size += chunk.value.byteLength;
      if (size > 4 * 1024 * 1024) {
        void reader.cancel().catch(() => {});
        throw new Error();
      }
      chunks.push(chunk.value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.length;
  }
  return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
}

export async function exportRelease(
  registryInput: unknown,
  categoryInput: unknown,
  settings: Settings,
  fetcher: Fetcher = fetch,
): Promise<VerifiedMerchantMapping[]> {
  try {
    const registry = await validatePublicRegistry(registryInput);
    if (!object(categoryInput) || categoryInput.schema_version !== '1.0.0' ||
        !Array.isArray(categoryInput.categories) || !Array.isArray(categoryInput.outer_labels)) {
      throw new Error();
    }
    const categories = new Set<string>();
    for (const category of categoryInput.categories) {
      if (!object(category) || typeof category.uuid !== 'string' ||
          !uuid.test(category.uuid) || categories.has(category.uuid)) throw new Error();
      categories.add(category.uuid);
    }
    if (categories.size === 0 || !/^[0-9a-f]{32}$/.test(settings.accountId) ||
        !uuid.test(settings.databaseId) || !/^[A-Za-z0-9_-]{1,512}$/.test(settings.token)) {
      throw new Error();
    }
    const response = await fetcher(`https://api.cloudflare.com/client/v4/accounts/${settings.accountId}/d1/database/${settings.databaseId}/query`, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(15000),
      headers: { Authorization: `Bearer ${settings.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ sql: verifiedMerchantExportSql }),
    });
    const body = await readResponse(response);
    if (!object(body) || body.success !== true || !Array.isArray(body.result) ||
        body.result.length !== 1 || !object(body.result[0]) ||
        body.result[0].success !== true || !Array.isArray(body.result[0].results) ||
        body.result[0].results.length > 10000) throw new Error();
    const rows: VerifiedMerchantMapping[] = [];
    for (const raw of body.result[0].results) {
      if (!object(raw) || Object.keys(raw).length !== 5 ||
          typeof raw.merchantId !== 'string' || typeof raw.digest !== 'string' ||
          typeof raw.scope !== 'string' || typeof raw.categoryId !== 'string' ||
          typeof raw.revision !== 'number') throw new Error();
      rows.push({ merchantId: raw.merchantId, digest: raw.digest, scope: raw.scope,
        categoryId: raw.categoryId, revision: raw.revision });
    }
    validateVerifiedMerchantMappings(rows, categories);
    const known = new Map(registry.merchants.map(m => [m.id, m]));
    const seen = new Set<string>();
    for (const row of rows) {
      const merchant = known.get(row.merchantId);
      if (!merchant || merchant.categoryMode !== 'single' ||
          merchant.digest !== row.digest || seen.has(row.merchantId)) throw new Error();
      seen.add(row.merchantId);
    }
    return rows.sort((a, b) => a.digest.localeCompare(b.digest) || a.scope.localeCompare(b.scope));
  } catch {
    throw new Error('Merchant release export failed');
  }
}
