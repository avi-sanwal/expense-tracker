import { test } from 'node:test';
import assert from 'node:assert/strict';
import { exportRelease } from './export_verified_release_lib.ts';

const id = 'sample-shop';
const category = '11111111-1111-4111-8111-111111111111';
const registry = { version: 1, merchants: [{ id, categoryMode: 'single', aliases: [{ name: 'Sample Shop', provenance: 'public' }] }] };
const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`expense-log:merchant:v1:${id}`))), b => b.toString(16).padStart(2, '0')).join('');
const row = { merchantId: id, digest, scope: id, categoryId: category, revision: 1 };
const env = { accountId: 'a'.repeat(32), databaseId: '11111111-1111-4111-8111-111111111111', token: 'sample-token' };

test('exports verified data via the fixed D1 query and validates registry', async () => {
  let request: RequestInit | undefined;
  const result = await exportRelease(registry, { schema_version: '1.0.0', outer_labels: [], categories: [{ uuid: category }] }, env, async (url, init) => {
    assert.equal(url, `https://api.cloudflare.com/client/v4/accounts/${env.accountId}/d1/database/${env.databaseId}/query`);
    request = init;
    return Response.json({ success: true, result: [{ success: true, results: [row] }] });
  });
  assert.deepEqual(result, [row]);
  assert.equal(request?.redirect, 'error');
  assert.match(JSON.parse(String(request?.body)).sql, /r.state = 'verified'/);
});

test('rejects invalid provider envelopes and registry mismatches without exposing errors', async () => {
  for (const payload of [{ success: false, errors: [{ message: 'secret' }] }, { success: true, result: [] }, { success: true, result: [{ success: true, results: [{ ...row, digest: 'f'.repeat(64) }] }] }]) {
    await assert.rejects(exportRelease(registry, { schema_version: '1.0.0', outer_labels: [], categories: [{ uuid: category }] }, env, async () => Response.json(payload)), { message: 'Merchant release export failed' });
  }
});

test('rejects unexpected fields, multiple results, HTTP failures, and redirects', async () => {
  const categories = { schema_version: '1.0.0', outer_labels: [], categories: [{ uuid: category }] };
  const invalid = [
    new Response('private error', { status: 500 }),
    Response.redirect('https://example.invalid', 302),
    Response.json({ success: true, result: [{ success: true, results: [{ ...row, private: 'value' }] }] }),
    Response.json({ success: true, result: [{ success: true, results: [] }, { success: true, results: [] }] }),
  ];
  for (const response of invalid) await assert.rejects(exportRelease(registry, categories, env, async () => response), { message: 'Merchant release export failed' });
});

test('rejects missing, multi, duplicate, or invalid category inputs before export', async () => {
  const categories = { schema_version: '1.0.0', outer_labels: [], categories: [{ uuid: category }] };
  const reply = () => Response.json({ success: true, result: [{ success: true, results: [row] }] });
  await assert.rejects(exportRelease({ version: 1, merchants: [] }, categories, env, async () => reply()));
  await assert.rejects(exportRelease({ ...registry, merchants: [{ ...registry.merchants[0], categoryMode: 'multi' }] }, categories, env, async () => reply()));
  await assert.rejects(exportRelease(registry, { ...categories, categories: [{ uuid: category }, { uuid: category }] }, env, async () => reply()));
});

test('rejects a response above the byte limit before parsing', async () => {
  const categories = { schema_version: '1.0.0', outer_labels: [], categories: [{ uuid: category }] };
  const oversized = new Response('x'.repeat(4 * 1024 * 1024 + 1));
  await assert.rejects(exportRelease(registry, categories, env, async () => oversized),
    { message: 'Merchant release export failed' });
});

test('rejects more mappings than the registry limit', async () => {
  const categories = { schema_version: '1.0.0', outer_labels: [], categories: [{ uuid: category }] };
  const result = { success: true, result: [{ success: true, results: Array(10001).fill(row) }] };
  await assert.rejects(exportRelease(registry, categories, env, async () => Response.json(result)),
    { message: 'Merchant release export failed' });
});
