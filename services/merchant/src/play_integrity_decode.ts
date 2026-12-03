type DecodeOptions = {
  packageName: string;
  integrityToken: string;
  accessToken: (signal: AbortSignal) => Promise<string>;
  fetcher: (url: string, init: RequestInit) => Promise<Response>;
  timeoutMillis?: number;
};
type DecodeResult = { ok: true; decoded: unknown } | { ok: false; reason: 'invalid' | 'unavailable' };

const maxTokenBytes = 16_384;
// Quotes and backslashes can each expand to two bytes in JSON.
const maxBodyBytes = maxTokenBytes * 2 + 21;
const maxResponseBytes = 262_144;
const defaultTimeoutMillis = 5_000;
const encoder = new TextEncoder();

export async function decodePlayIntegrityToken(options: DecodeOptions): Promise<DecodeResult> {
  const timeout = options.timeoutMillis ?? defaultTimeoutMillis;
  if (typeof options.packageName !== 'string' || options.packageName.length > 255 ||
      !/^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+$/.test(options.packageName) ||
      typeof options.integrityToken !== 'string' || options.integrityToken.length === 0 ||
      options.integrityToken.length > maxTokenBytes ||
      !/^[\x21-\x7e]+$/.test(options.integrityToken) ||
      !Number.isSafeInteger(timeout) || timeout <= 0 || timeout > 30_000) {
    return { ok: false, reason: 'invalid' };
  }
  const body = JSON.stringify({ integrityToken: options.integrityToken });
  if (encoder.encode(body).length > maxBodyBytes) return { ok: false, reason: 'invalid' };
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_, reject) => {
    timer = setTimeout(() => { controller.abort(); reject(new Error('timeout')); }, timeout);
  });
  try {
    const decoded = await Promise.race([decode(options, body, controller.signal), deadline]);
    return { ok: true, decoded };
  } catch {
    return { ok: false, reason: 'unavailable' };
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

async function decode(options: DecodeOptions, body: string, signal: AbortSignal): Promise<unknown> {
  const accessToken = await options.accessToken(signal);
  if (signal.aborted || typeof accessToken !== 'string' || accessToken.length === 0 ||
      accessToken.length > 8_192 || !/^[A-Za-z0-9._~+/-]+=*$/.test(accessToken)) {
    throw new Error('invalid credential');
  }
  const response = await options.fetcher(
    `https://playintegrity.googleapis.com/v1/${options.packageName}:decodeIntegrityToken`,
    { method: 'POST', redirect: 'manual', signal,
      headers: { Authorization: `Bearer ${accessToken}`, 'Content-Type': 'application/json' }, body },
  );
  if (response.status !== 200 || response.redirected || response.body === null) {
    if (response.body !== null) void response.body.cancel().catch(() => {});
    throw new Error('decode failed');
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      size += chunk.value.length;
      if (size > maxResponseBytes) {
        void reader.cancel().catch(() => {});
        throw new Error('response too large');
      }
      chunks.push(chunk.value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  const decoded: unknown = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
  if (typeof decoded !== 'object' || decoded === null || Array.isArray(decoded) ||
      !('tokenPayloadExternal' in decoded) || typeof decoded.tokenPayloadExternal !== 'object' ||
      decoded.tokenPayloadExternal === null || Array.isArray(decoded.tokenPayloadExternal)) {
    throw new Error('invalid response');
  }
  return decoded;
}
