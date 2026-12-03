import { exportVerifiedMerchantMappings, type VerifiedMerchantMapping } from './bundle_export';
import { verifyCandidate } from './operator_verification';
import { syncPublicRegistry } from './registry_sync';
import { setSuppression } from './suppression';

type LocalTarget = { kind: 'local'; db: D1Database };
type Tuple = { merchantId: string; scope: string; categoryId: string };
type Command =
  | { kind: 'sync'; registry: unknown }
  | { kind: 'verify'; merchantId: string; scope: string; candidateRevision: number; evidenceReference: string }
  | ({ kind: 'suppress' | 'release' } & Tuple)
  | { kind: 'export' };
type Result = { ok: false; error: 'operation_failed' } | { ok: true; revision?: number; categoryId?: string; mappings?: VerifiedMerchantMapping[] };

export async function dispatchLocalOperator(target: LocalTarget, command: Command, allowedCategoryIds: ReadonlySet<string>): Promise<Result> {
  if (target.kind !== 'local') return { ok: false, error: 'operation_failed' };
  try {
    switch (command.kind) {
      case 'sync':
        await syncPublicRegistry(target.db, command.registry);
        return { ok: true };
      case 'verify': {
        const result = await verifyCandidate(target.db, command, allowedCategoryIds);
        return { ok: true, ...result };
      }
      case 'suppress':
      case 'release':
        await setSuppression(target.db, command, command.kind);
        return { ok: true };
      case 'export':
        return { ok: true, mappings: await exportVerifiedMerchantMappings(target.db, allowedCategoryIds) };
    }
    return { ok: false, error: 'operation_failed' };
  } catch {
    return { ok: false, error: 'operation_failed' };
  }
}
