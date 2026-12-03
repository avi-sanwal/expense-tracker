import { describe, expect, it } from 'vitest';
import { createGoogleOAuthTokenSource } from '../src/google_oauth_token';

const decode = (part: string) => JSON.parse(atob(part.replace(/-/g, '+').replace(/_/g, '/')));

describe('Google OAuth token source', () => {
  it('signs scoped claims, exchanges at the fixed endpoint and caches before expiry', async () => {
    let now = 1_700_000_000_000;
    let calls = 0;
    let input = '';
    const source = createGoogleOAuthTokenSource({
      issuer: 'test@example.iam.gserviceaccount.com', now: () => now,
      sign: async bytes => { input = new TextDecoder().decode(bytes); return new Uint8Array([1, 2, 3]); },
      fetcher: async (url, init) => {
        calls++;
        expect(url).toBe('https://oauth2.googleapis.com/token');
        expect(init?.redirect).toBe('manual');
        const body = new URLSearchParams(init?.body as string);
        expect(body.get('grant_type')).toBe('urn:ietf:params:oauth:grant-type:jwt-bearer');
        expect(body.get('assertion')).toBe(`${input}.AQID`);
        return Response.json({ access_token: 'sample-token', token_type: 'Bearer', expires_in: 120 });
      },
    });
    expect(await source()).toBe('sample-token');
    expect(decode(input.split('.')[0])).toEqual({ alg: 'RS256', typ: 'JWT' });
    expect(decode(input.split('.')[1])).toEqual({ iss: 'test@example.iam.gserviceaccount.com', scope: 'https://www.googleapis.com/auth/playintegrity', aud: 'https://oauth2.googleapis.com/token', iat: 1700000000, exp: 1700003600 });
    expect(await source()).toBe('sample-token');
    expect(calls).toBe(1);
    now += 61_000;
    expect(await source()).toBe('sample-token');
    expect(calls).toBe(2);
  });

  it('fails closed on denied, redirect, malformed, oversized and failed responses without exposing secrets', async () => {
    for (const fetcher of [
      async () => new Response('sensitive', { status: 403 }),
      async () => new Response(null, { status: 302, headers: { Location: 'https://example.com' } }),
      async () => Response.json({ access_token: 'sample', token_type: 'Basic', expires_in: 100 }),
      async () => new Response('x'.repeat(16385)),
      async () => { throw new Error('sensitive'); },
    ]) {
      const source = createGoogleOAuthTokenSource({ issuer: 'test@example.iam.gserviceaccount.com', sign: async () => new Uint8Array([1]), fetcher });
      await expect(source()).rejects.toThrow('OAuth unavailable');
    }
  });

  it('times out a stalled signer and tries again only on the next call', async () => {
    let calls = 0;
    const source = createGoogleOAuthTokenSource({ issuer: 'test@example.iam.gserviceaccount.com', timeoutMillis: 5, sign: async () => { calls++; return new Promise(() => {}); } });
    await expect(source()).rejects.toThrow('OAuth unavailable');
    expect(calls).toBe(1);
    await expect(source()).rejects.toThrow('OAuth unavailable');
    expect(calls).toBe(2);
  });

  it('does not return a token whose lifetime elapsed during the exchange', async () => {
    let now = 100000;
    const source = createGoogleOAuthTokenSource({
      issuer: 'test@example.iam.gserviceaccount.com', now: () => now,
      sign: async () => new Uint8Array([1]),
      fetcher: async () => { now += 2000; return Response.json({ access_token: 'sample', token_type: 'Bearer', expires_in: 1 }); },
    });
    await expect(source()).rejects.toThrow('OAuth unavailable');
  });
});
