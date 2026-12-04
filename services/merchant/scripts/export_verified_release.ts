import { readFile, writeFile } from 'node:fs/promises';
import { exportRelease } from './export_verified_release_lib.ts';

try {
  const [registryPath, categoriesPath, outputPath] = process.argv.slice(2);
  if (process.argv.length !== 5) throw new Error();
  const registry = JSON.parse(await readFile(registryPath, 'utf8'));
  const categories = JSON.parse(await readFile(categoriesPath, 'utf8'));
  const rows = await exportRelease(registry, categories, {
    accountId: process.env.CLOUDFLARE_ACCOUNT_ID ?? '',
    databaseId: process.env.CLOUDFLARE_D1_DATABASE_ID ?? '',
    token: process.env.CLOUDFLARE_D1_READ_TOKEN ?? '',
  });
  await writeFile(outputPath, `${JSON.stringify(rows, null, 2)}\n`, { flag: 'wx' });
} catch {
  console.error('Merchant release export failed');
  process.exitCode = 1;
}
