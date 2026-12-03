import { describe, expect, it } from 'vitest';
import { decodePlayIntegrityToken } from '../src/play_integrity_decode';

const payload = { tokenPayloadExternal: { requestDetails: { requestHash: 'sample' } } };
const token = async () => 'sample-oauth-token';

describe('Play Integrity decode transport', () => {
  it('posts the token to the fixed Google endpoint using OAuth without redirects', async () => {
    let url = '';
    let options: RequestInit | undefined;
    const result = await decodePlayIntegrityToken({ packageName: 'com.example.expense', integrityToken: 'sample-integrity-token',
      accessToken: token, fetcher: async (input, init) => {
        url = input; options = init;
        return new Response(JSON.stringify(payload), { status: 200 });
      } });
    expect(url).toBe('https://playintegrity.googleapis.com/v1/com.example.expense:decodeIntegrityToken');
    expect(options?.method).toBe('POST');
    expect(options?.redirect).toBe('manual');
    expect(new Headers(options?.headers).get('authorization')).toBe('Bearer sample-oauth-token');
    expect(new Headers(options?.headers).get('content-type')).toBe('application/json');
    expect(JSON.parse(options?.body as string)).toEqual({ integrityToken: 'sample-integrity-token' });
    expect(result).toEqual({ ok: true, decoded: payload });
  });

  it('rejects invalid package or oversized input before calling providers', async () => {
    let called = false;
    const fetcher = async () => { called = true; return new Response('{}'); };
    const accessToken = async () => { called = true; return 'sample'; };
    for (const [packageName, integrityToken] of [
      ['../other', 'sample'], ['com.example.app?x=1', 'sample'],
      ['com.example.app', 'a'.repeat(16_385)], ['com.example.app', ''],
      ['com.example.app', 'not printable\n'], ['com.example.app', 'not printable '],
      ['com.example.app', '１２３４'],
    ]) {
      expect(await decodePlayIntegrityToken({ packageName, integrityToken, accessToken, fetcher })).toEqual({ ok: false, reason: 'invalid' });
    }
    expect(called).toBe(false);
  });

  it('accepts the full 16 KiB printable limit including JSON-escaped characters', async () => {
    const integrityToken = '\\'.repeat(16_384);
    let sentBody = '';
    const result = await decodePlayIntegrityToken({ packageName: 'com.example.app', integrityToken,
      accessToken: token, fetcher: async (_, init) => {
        sentBody = init.body as string;
        return new Response(JSON.stringify(payload), { status: 200 });
      } });
    expect(result.ok).toBe(true);
    expect(new TextEncoder().encode(sentBody).length).toBe(32_789);
    expect(JSON.parse(sentBody)).toEqual({ integrityToken });
  });

  it('fails closed on redirects, HTTP errors, malformed and oversized responses', async () => {
    for (const response of [
      new Response('', { status: 302, headers: { Location: 'https://example.invalid/' } }),
      new Response('private response', { status: 403 }),
      new Response('{invalid', { status: 200 }),
      new Response(JSON.stringify({ tokenPayloadExternal: [] }), { status: 200 }),
      new Response('x'.repeat(262_145), { status: 200 }),
    ]) {
      expect(await decodePlayIntegrityToken({ packageName: 'com.example.app', integrityToken: 'sample', accessToken: token,
        fetcher: async () => response })).toEqual({ ok: false, reason: 'unavailable' });
    }
  });

  it('fails closed on OAuth, network and timeout without exposing error text', async () => {
    const args = { packageName: 'com.example.app', integrityToken: 'sample', timeoutMillis: 10 };
    expect(await decodePlayIntegrityToken({ ...args, accessToken: async () => { throw new Error('private credential'); },
      fetcher: async () => new Response('{}') })).toEqual({ ok: false, reason: 'unavailable' });
    expect(await decodePlayIntegrityToken({ ...args, accessToken: token,
      fetcher: async () => { throw new Error('private network response'); } })).toEqual({ ok: false, reason: 'unavailable' });
    let signal: AbortSignal | undefined;
    expect(await decodePlayIntegrityToken({ ...args, accessToken: token,
      fetcher: async (_, init) => { signal = init.signal ?? undefined; return new Promise(() => {}); } }))
      .toEqual({ ok: false, reason: 'unavailable' });
    expect(signal?.aborted).toBe(true);
  });

  it('does not start a request if a delayed credential arrives after the deadline', async () => {
    let fetches = 0;
    const result = await decodePlayIntegrityToken({
      packageName: 'com.example.app', integrityToken: 'sample', timeoutMillis: 5,
      accessToken: () => new Promise((resolve) => setTimeout(() => resolve('sample'), 20)),
      fetcher: async () => { fetches++; return new Response('{}'); },
    });
    expect(result).toEqual({ ok: false, reason: 'unavailable' });
    await new Promise((resolve) => setTimeout(resolve, 25));
    expect(fetches).toBe(0);
  });
});
