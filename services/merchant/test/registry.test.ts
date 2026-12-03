import { expect, it } from 'vitest';
import { validatePublicRegistry } from '../src/registry';
import vectors from './fixtures/merchant_alias_normalization.json';

const sample = () => ({ version: 1, merchants: [{ id: 'sample-shop', categoryMode: 'single', aliases: [{ name: 'Sample Shop', provenance: 'public-registry' }] }] });

it('matches the shared app normalization vectors', async () => {
  for (const vector of vectors) {
    const input = { version: 1, merchants: [{ id: 'sample', categoryMode: 'single', aliases: [{ name: vector.input, provenance: 'source' }] }] };
    if (vector.key === '') {
      await expect(validatePublicRegistry(input)).rejects.toThrow();
    } else {
      expect((await validatePublicRegistry(input)).merchants[0].aliases[0].normalizedKey).toBe(vector.key);
    }
  }
});

it('derives the documented v1 domain digest only for curated entries', async () => {
  const result = await validatePublicRegistry(sample());
  expect(result.merchants).toEqual([{ id: 'sample-shop', categoryMode: 'single', digest: '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc', aliases: [{ name: 'Sample Shop', provenance: 'public-registry', normalizedKey: 'sample shop' }] }]);
});

it('uses the app alias key for punctuation, whitespace, and Unicode text', async () => {
  const alias = (name: string) => ({ name, provenance: 'source' });
  const merchant = (id: string, name: string) => ({ id, categoryMode: 'single', aliases: [alias(name)] });
  await expect(validatePublicRegistry({ version: 1, merchants: [merchant('one', 'Sample-Shop'), merchant('two', 'sample   shop')] })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [merchant('one', '---')] })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [merchant('one', '\u0301')] })).rejects.toThrow();
  const result = await validatePublicRegistry({ version: 1, merchants: [merchant('one', 'नमस्ते-दुकान १२३')] });
  expect(result.merchants[0].aliases[0].normalizedKey).toBe('नमस्ते दुकान १२३');
});

it('preserves explicit multi-category mode without assigning a category', async () => {
  const result = await validatePublicRegistry({ version: 1, merchants: [{ id: 'sample-multi', categoryMode: 'multi', aliases: [{ name: 'Sample Multi', provenance: 'source' }] }] });
  expect(result.merchants[0].categoryMode).toBe('multi');
  expect(result.merchants[0]).not.toHaveProperty('category');
});

it('rejects malformed and duplicate registry identities and ambiguous aliases', async () => {
  await expect(validatePublicRegistry({ ...sample(), version: 2 })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [{ id: 'USER TEXT', categoryMode: 'single', aliases: [] }] })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [sample().merchants[0], sample().merchants[0]] })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [sample().merchants[0], { id: 'another-shop', categoryMode: 'single', aliases: [{ name: 'sample shop', provenance: 'source' }] }] })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [{ id: 'shop', categoryMode: 'single', aliases: [{ name: 'Shop', provenance: '' }] }] })).rejects.toThrow();
  await expect(validatePublicRegistry({ version: 1, merchants: [{ id: 'shop', categoryMode: 'unknown', aliases: [{ name: 'Shop', provenance: 'source' }] }] })).rejects.toThrow();
  await expect(validatePublicRegistry({ ...sample(), unknown: 'x' })).rejects.toThrow();
});
