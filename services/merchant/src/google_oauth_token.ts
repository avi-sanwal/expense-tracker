const endpoint = 'https://oauth2.googleapis.com/token';
const scope = 'https://www.googleapis.com/auth/playintegrity';
const encoder = new TextEncoder();

function base64url(bytes: Uint8Array): string {
  return btoa(Array.from(bytes, byte => String.fromCharCode(byte)).join(''))
    .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function createGoogleOAuthTokenSource(options: {
  issuer: string;
  sign: (input: Uint8Array) => Promise<Uint8Array>;
  fetcher?: typeof fetch;
  now?: () => number;
  timeoutMillis?: number;
}): () => Promise<string> {
  let cached: { token: string; refreshAt: number } | undefined;
  const now = options.now ?? Date.now;
  const timeout = options.timeoutMillis ?? 5000;
  return async () => {
    const started = now();
    if (cached && started < cached.refreshAt) return cached.token;
    cached = undefined;
    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      if (!Number.isSafeInteger(started) || started < 0 || !Number.isInteger(timeout) || timeout < 1 || timeout > 30000 ||
          !/^[A-Za-z0-9._+-]{1,200}@[A-Za-z0-9.-]{1,200}$/.test(options.issuer)) throw new Error();
      const expires = Math.floor(started / 1000);
      const input = `${base64url(encoder.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })))}.${base64url(encoder.encode(JSON.stringify({ iss: options.issuer, scope, aud: endpoint, iat: expires, exp: expires + 3600 })))}`;
      const work = async () => {
        const signature = await options.sign(encoder.encode(input));
        if (controller.signal.aborted || !(signature instanceof Uint8Array) || signature.length < 1 || signature.length > 1024) throw new Error();
        const body = new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${input}.${base64url(signature)}` });
        const response = await (options.fetcher ?? fetch)(endpoint, { method: 'POST', redirect: 'manual', signal: controller.signal, headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: body.toString() });
        if (!response.ok || !response.body) throw new Error();
        const reader = response.body.getReader();
        const chunks: Uint8Array[] = [];
        let length = 0;
        for (;;) {
          const result = await reader.read();
          if (result.done) break;
          length += result.value.byteLength;
          if (length > 16384) { await reader.cancel(); throw new Error(); }
          chunks.push(result.value);
        }
        const bytes = new Uint8Array(length);
        let offset = 0;
        for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
        const value: unknown = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
        if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error();
        const record = value as Record<string, unknown>;
        if (typeof record.access_token !== 'string' || !/^[\x21-\x7e]{1,8192}$/.test(record.access_token) || record.token_type !== 'Bearer' ||
            typeof record.expires_in !== 'number' || !Number.isInteger(record.expires_in) || record.expires_in < 1 || record.expires_in > 3600 || controller.signal.aborted) throw new Error();
        if (now() >= started + record.expires_in * 1000) throw new Error();
        const refreshAt = started + Math.max(0, record.expires_in - 60) * 1000;
        if (now() < refreshAt) cached = { token: record.access_token, refreshAt };
        return record.access_token;
      };
      const deadline = new Promise<never>((_, reject) => { timer = setTimeout(() => { controller.abort(); reject(new Error()); }, timeout); });
      return await Promise.race([work(), deadline]);
    } catch {
      throw new Error('OAuth unavailable');
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      controller.abort();
    }
  };
}
