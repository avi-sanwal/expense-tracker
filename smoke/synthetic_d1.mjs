import { readFileSync } from 'node:fs';

// Replaces fetch for this test process; never delegates to the network.
globalThis.fetch = async (url, init) => {
  const expected = 'https://api.cloudflare.com/client/v4/accounts/' +
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/d1/database/' +
    '11111111-1111-4111-8111-111111111111/query';
  if (url !== expected || init.method !== 'POST' || init.redirect !== 'error') {
    throw new Error('Unexpected synthetic provider request');
  }
  const categoryId = JSON.parse(readFileSync('assets/categories/built_in_categories.json')).categories[0].uuid;
  const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',
    new TextEncoder().encode('expense-log:merchant:v1:sample-shop'))),
    byte => byte.toString(16).padStart(2, '0')).join('');
  return Response.json({success: true, result: [{success: true, results: [
    {merchantId: 'sample-shop', digest, scope: 'sample-shop', categoryId, revision: 1},
  ]}]});
};
