type PublicAlias = { name: string; provenance: string; normalizedKey: string };
type PublicMerchant = { id: string; digest: string; categoryMode: 'single' | 'multi'; aliases: PublicAlias[] };
type PublicRegistry = { version: 1; merchants: PublicMerchant[] };

function record(value: unknown, keys: readonly string[]): Record<string, unknown> {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid public registry');
  const result = Object.fromEntries(Object.entries(value));
  if (Object.keys(result).length !== keys.length || keys.some((key) => !Object.hasOwn(result, key))) {
    throw new Error('Invalid public registry');
  }
  return result;
}

function text(value: unknown, max: number): string {
  if (typeof value !== 'string' || value.trim() !== value || value.length === 0 || value.length > max) {
    throw new Error('Invalid public registry');
  }
  return value;
}

export async function validatePublicRegistry(input: unknown): Promise<PublicRegistry> {
  const root = record(input, ['version', 'merchants']);
  if (root.version !== 1 || !Array.isArray(root.merchants) || root.merchants.length > 10000) {
    throw new Error('Invalid public registry');
  }
  const ids = new Set<string>();
  const aliases = new Set<string>();
  const merchants: PublicMerchant[] = [];
  for (const item of root.merchants) {
    const entry = record(item, ['id', 'categoryMode', 'aliases']);
    const id = text(entry.id, 128);
    const categoryMode = entry.categoryMode;
    if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(id) || ids.has(id) ||
        (categoryMode !== 'single' && categoryMode !== 'multi') ||
        !Array.isArray(entry.aliases) || entry.aliases.length === 0 || entry.aliases.length > 100) {
      throw new Error('Invalid public registry');
    }
    ids.add(id);
    const publicAliases: PublicAlias[] = [];
    for (const raw of entry.aliases) {
      const alias = record(raw, ['name', 'provenance']);
      const name = text(alias.name, 200);
      const provenance = text(alias.provenance, 512);
      const normalized = name.toLowerCase().replace(/[^\p{L}\p{M}\p{N}]+/gu, ' ').trim();
      if (!/[\p{L}\p{N}]/u.test(normalized) || aliases.has(normalized)) throw new Error('Invalid public registry');
      aliases.add(normalized);
      if (aliases.size > 10000) throw new Error('Invalid public registry');
      publicAliases.push({ name, provenance, normalizedKey: normalized });
    }
    const bytes = new TextEncoder().encode(`expense-log:merchant:v1:${id}`);
    const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)),
      (byte) => byte.toString(16).padStart(2, '0')).join('');
    merchants.push({ id, digest, categoryMode, aliases: publicAliases });
  }
  return { version: 1, merchants };
}
