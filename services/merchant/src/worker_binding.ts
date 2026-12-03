import readOnlyWorker from './index';
import { contribute, ContributionRequestConflict, ContributionSuppressed } from './contribution';
import {
  handleMerchantContribution, merchantContributionPath, type ContributionDependencies,
} from './contribution_route';
import { reserveVerification } from './verification_budget';

type ConfigurationFields = Pick<ContributionDependencies,
  'enabled' | 'builtInCategoryIds' | 'policy' | 'nowMillis' | 'accessToken' | 'fetcher'>;
export type MerchantWriteConfiguration = ConfigurationFields & {
  limits: Parameters<typeof reserveVerification>[2];
  // Operator-verified exclusive capacity after reserving provider headroom.
  providerDailyCapacity: number;
};

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const packagePattern = /^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+$/;
const signerPattern = /^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]=?$/;

export function createMerchantWorker(configuration?: MerchantWriteConfiguration) {
  const writes = configuration?.enabled === true ? validated(configuration) : undefined;
  return {
    async fetch(request: Request, env: { DB: D1Database }): Promise<Response> {
      if (new URL(request.url).pathname !== merchantContributionPath) {
        return readOnlyWorker.fetch(request, env);
      }
      return handleMerchantContribution(request, writes && writeDependencies(env.DB, writes));
    },
  };
}

function validated(configuration: MerchantWriteConfiguration): MerchantWriteConfiguration {
  const { limits, policy } = configuration;
  const builtInCategoryIds = new Set(configuration.builtInCategoryIds);
  const signers = Object.entries(policy.allowedSignersByVersion);
  const validBudget = (value: number) =>
    Number.isSafeInteger(value) && value >= 1 && value <= 1_000_000_000;
  // A provider window of up to 25 hours can overlap three UTC budget days.
  // Verify the actual reset and available capacity before activation.
  if (builtInCategoryIds.size === 0 || builtInCategoryIds.size > 1_000 ||
      [...builtInCategoryIds].some((id) => !uuidPattern.test(id)) ||
      !validBudget(configuration.providerDailyCapacity) ||
      !validBudget(limits.global) || !validBudget(limits.merchant) ||
      limits.global > 1_000 || limits.merchant > limits.global ||
      limits.global * 3 > configuration.providerDailyCapacity ||
      !packagePattern.test(policy.packageName) || policy.packageName.length > 255 ||
      !Number.isSafeInteger(policy.maxAgeMillis) || policy.maxAgeMillis < 1 || policy.maxAgeMillis > 300_000 ||
      !Number.isSafeInteger(policy.maxFutureSkewMillis) || policy.maxFutureSkewMillis < 0 || policy.maxFutureSkewMillis > 30_000 ||
      signers.length === 0 || signers.some(([version, values]) =>
        !/^[1-9][0-9]{0,18}$/.test(version) || BigInt(version) > 9_223_372_036_854_775_807n ||
        !Array.isArray(values) || values.length === 0 || values.some((value) => !signerPattern.test(value))) ||
      typeof configuration.nowMillis !== 'function' ||
      typeof configuration.accessToken !== 'function' ||
      typeof configuration.fetcher !== 'function') {
    throw new Error('Invalid merchant write configuration');
  }
  return {
    ...configuration,
    builtInCategoryIds,
    limits: { ...limits },
    policy: { ...policy, allowedSignersByVersion: Object.fromEntries(
      signers.map(([version, values]) => [version, [...values]]),
    ) },
  };
}

function writeDependencies(
  db: D1Database,
  configuration: MerchantWriteConfiguration,
): ContributionDependencies {
  return {
    ...configuration,
    isAdmittedMerchant: async (digest) => {
      const merchant = await db.prepare(`
        SELECT 1 AS admitted FROM merchants m
        JOIN merchant_registry_metadata registry ON registry.merchant_id = m.id
        WHERE m.digest = ? AND registry.category_mode = 'single'
      `).bind(digest).first();
      return merchant !== null;
    },
    reserveVerification: (digest) => reserveVerification(db, digest, configuration.limits),
    commit: async (input) => {
      try {
        const receipt = await contribute(db, input, configuration.builtInCategoryIds);
        return { status: 'recorded', receipt };
      } catch (cause) {
        if (cause instanceof ContributionRequestConflict) return { status: 'conflict' };
        if (cause instanceof ContributionSuppressed) return { status: 'suppressed' };
        return { status: 'unavailable' };
      }
    },
  };
}
