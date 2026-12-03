import readOnlyWorker from './index';
import { handleMerchantContribution, merchantContributionPath } from './contribution_route';
import { createGoogleOAuthTokenSource } from './google_oauth_token';
import { createMerchantWorker, type MerchantWriteConfiguration } from './worker_binding';

export type ConfiguredMerchantEnvironment = {
  DB?: D1Database;
  MERCHANT_WRITE_CONFIGURATION?: string;
  MERCHANT_OAUTH_ISSUER?: string;
  MERCHANT_OAUTH_PKCS8?: string;
};

type OutboundFetch = MerchantWriteConfiguration['fetcher'];
type WritePolicy = Omit<MerchantWriteConfiguration, 'accessToken' | 'fetcher' | 'nowMillis'>;
type Entry = ReturnType<typeof createMerchantWorker>;

const unavailable = () => new Response('{"error":"unavailable"}', {
  status: 503,
  headers: { 'Cache-Control': 'no-store', 'Content-Type': 'application/json' },
});
const invalidConfiguration = () => new Error('Invalid merchant write configuration');

export function createConfiguredMerchantEntry(options: {
  fetcher?: OutboundFetch;
  nowMillis?: () => number;
} = {}) {
  const fetcher = options.fetcher ?? ((url, init) => fetch(url, init));
  const nowMillis = options.nowMillis ?? Date.now;
  let cached: {
    db: D1Database | undefined;
    raw: string;
    issuer: string | undefined;
    pem: string | undefined;
    entry: Promise<Entry | null | undefined>;
  } | undefined;

  return {
    async fetch(request: Request, env: ConfiguredMerchantEnvironment): Promise<Response> {
      const db = env.DB;
      if (new URL(request.url).pathname !== merchantContributionPath) {
        return db == null ? unavailable() : readOnlyWorker.fetch(request, { DB: db });
      }

      const raw = env.MERCHANT_WRITE_CONFIGURATION;
      if (raw === undefined) {
        cached = undefined;
        return handleMerchantContribution(request);
      }
      const issuer = env.MERCHANT_OAUTH_ISSUER;
      const pem = env.MERCHANT_OAUTH_PKCS8;
      if (cached?.db !== db || cached?.raw !== raw ||
          cached?.issuer !== issuer || cached?.pem !== pem) {
        cached = {
          db, raw, issuer, pem,
          entry: buildEntry(db, raw, issuer, pem, fetcher, nowMillis).catch(() => undefined),
        };
      }
      const entry = await cached.entry;
      if (entry === null) return handleMerchantContribution(request);
      if (entry === undefined || db === undefined) return unavailable();
      return entry.fetch(request, { DB: db });
    },
  };
}

async function buildEntry(
  db: D1Database | undefined,
  raw: string,
  issuer: string | undefined,
  pem: string | undefined,
  fetcher: OutboundFetch,
  nowMillis: () => number,
): Promise<Entry | null> {
  const policy = parseWritePolicy(raw);
  if (policy === null) return null;
  if (db == null || typeof db.batch !== 'function' || typeof db.prepare !== 'function' ||
      typeof issuer !== 'string' ||
      !/^[A-Za-z0-9._+-]{1,200}@[A-Za-z0-9.-]{1,200}$/.test(issuer) ||
      typeof pem !== 'string') throw invalidConfiguration();

  let signingKey: CryptoKey;
  const accessToken = createGoogleOAuthTokenSource({
    issuer, now: nowMillis,
    fetcher: (url, init) => fetcher(String(url), init ?? {}),
    sign: async (input, signal) => {
      if (signal.aborted) throw invalidConfiguration();
      const signature = await crypto.subtle.sign(
        'RSASSA-PKCS1-v1_5', signingKey, Uint8Array.from(input),
      );
      if (signal.aborted) throw invalidConfiguration();
      return new Uint8Array(signature);
    },
  });
  const worker = createMerchantWorker({ ...policy, accessToken, fetcher, nowMillis });
  signingKey = await importSigningKey(pem);
  return worker;
}

function parseWritePolicy(raw: string): WritePolicy | null {
  if (raw.length > 65_536) throw invalidConfiguration();
  const input: unknown = JSON.parse(raw);
  if (isRecord(input) && input.enabled === false &&
      Object.keys(input).length === 1) return null;
  const config = fields(input,
    ['enabled', 'builtInCategoryIds', 'policy', 'limits', 'providerDailyCapacity']);
  const policy = fields(config.policy,
    ['packageName', 'allowedSignersByVersion', 'maxAgeMillis', 'maxFutureSkewMillis']);
  const limits = fields(config.limits, ['global', 'merchant']);
  if (config.enabled !== true || !isStringList(config.builtInCategoryIds) ||
      typeof config.providerDailyCapacity !== 'number' ||
      typeof policy.packageName !== 'string' || typeof policy.maxAgeMillis !== 'number' ||
      typeof policy.maxFutureSkewMillis !== 'number' ||
      !isRecord(policy.allowedSignersByVersion) ||
      typeof limits.global !== 'number' || typeof limits.merchant !== 'number') {
    throw invalidConfiguration();
  }
  const allowedSignersByVersion = Object.entries(policy.allowedSignersByVersion)
    .map(([version, values]) => {
      if (!isStringList(values)) throw invalidConfiguration();
      return [version, values] as const;
    });
  const builtInCategoryIds = new Set(config.builtInCategoryIds);
  if (builtInCategoryIds.size !== config.builtInCategoryIds.length) throw invalidConfiguration();
  return {
    enabled: true,
    builtInCategoryIds,
    providerDailyCapacity: config.providerDailyCapacity,
    limits: { global: limits.global, merchant: limits.merchant },
    policy: {
      packageName: policy.packageName,
      maxAgeMillis: policy.maxAgeMillis,
      maxFutureSkewMillis: policy.maxFutureSkewMillis,
      allowedSignersByVersion: Object.fromEntries(allowedSignersByVersion),
    },
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function fields(value: unknown, keys: string[]): Record<string, unknown> {
  if (!isRecord(value) || Object.keys(value).length !== keys.length ||
      !keys.every((key) => Object.hasOwn(value, key))) throw invalidConfiguration();
  return value;
}

function isStringList(value: unknown): value is string[] {
  return Array.isArray(value) && value.every((item) => typeof item === 'string');
}

async function importSigningKey(pem: string): Promise<CryptoKey> {
  if (pem.length > 8_192) throw invalidConfiguration();
  const normalized = pem.replace(/\r\n/g, '\n');
  const found = /^-----BEGIN PRIVATE KEY-----\n([A-Za-z0-9+/=\n]+)\n-----END PRIVATE KEY-----\n?$/
    .exec(normalized);
  if (!found) throw invalidConfiguration();
  const encoded = found[1].replace(/\n/g, '');
  const decoded = atob(encoded);
  if (btoa(decoded) !== encoded) throw invalidConfiguration();
  const bytes = Uint8Array.from(decoded, (character) => character.charCodeAt(0));
  try {
    const key = await crypto.subtle.importKey(
      'pkcs8', bytes, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign'],
    );
    if ((key.algorithm as RsaHashedKeyAlgorithm).modulusLength < 2_048) {
      throw invalidConfiguration();
    }
    return key;
  } finally {
    bytes.fill(0);
  }
}

export default createConfiguredMerchantEntry();
