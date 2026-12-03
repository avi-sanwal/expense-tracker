type LookupEnvironment = { DB: Pick<D1Database, 'prepare'> };
type Mapping = { category_id: string; state: string; revision: number };

const headers = { 'Cache-Control': 'no-store', 'Content-Type': 'application/json' };
const response = (body: string, status: number) => new Response(body, { status, headers });

export default {
  async fetch(request: Request, env: LookupEnvironment): Promise<Response> {
    const url = new URL(request.url);
    if (!url.pathname.startsWith('/v1/merchants/')) {
      return new Response('Not found', { status: 404, headers: { 'Cache-Control': 'no-store' } });
    }
    const contentType = request.headers.get('content-type')?.trim().toLowerCase() ?? '';
    if (request.method !== 'POST' || url.pathname !== '/v1/merchants/lookup' || url.search ||
        !/^text\/plain(?:\s*;\s*charset\s*=\s*utf-8)?$/.test(contentType) || request.body === null) {
      return response('{"error":"invalid request"}', 400);
    }
    const reader = request.body.getReader();
    let digest = '';
    try {
      while (true) {
        const chunk = await reader.read();
        if (chunk.done) break;
        if (digest.length + chunk.value.length > 64) {
          void reader.cancel().catch(() => {});
          return response('{"error":"invalid request"}', 400);
        }
        for (const byte of chunk.value) digest += String.fromCharCode(byte);
      }
    } catch {
      return response('{"error":"invalid request"}', 400);
    } finally {
      reader.releaseLock();
    }
    if (!/^[0-9a-f]{64}$/.test(digest)) return response('{"error":"invalid request"}', 400);
    try {
      const result = await env.DB.prepare(`
        SELECT r.category_id, r.state, r.revision
        FROM merchants m
        JOIN merchant_registry_metadata registry ON registry.merchant_id = m.id
          AND registry.category_mode = 'single'
        JOIN current_mappings c ON c.merchant_id = m.id
        JOIN mapping_revisions r ON r.merchant_id = c.merchant_id
          AND r.scope = c.scope AND r.revision = c.revision
        WHERE m.digest = ?
          AND c.scope = m.id
          AND NOT EXISTS (
            SELECT 1 FROM current_mappings other
            WHERE other.merchant_id = c.merchant_id AND other.scope <> c.scope
          )
          AND NOT EXISTS (
            SELECT 1 FROM current_merchant_suppressions suppression
            WHERE suppression.merchant_id = c.merchant_id AND suppression.scope = c.scope
              AND suppression.category_id = r.category_id
          )
        LIMIT 2
      `).bind(digest).all<Mapping>();
      if (result.results.length !== 1) return response('{"error":"not found"}', 404);
      const row = result.results[0];
      if ((row.state !== 'accepted' && row.state !== 'verified') ||
          typeof row.category_id !== 'string' ||
          !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(row.category_id) ||
          !Number.isSafeInteger(row.revision) || row.revision <= 0) {
        return response('{"error":"not found"}', 404);
      }
      return response(JSON.stringify({ categoryId: row.category_id, status: row.state, revision: row.revision }), 200);
    } catch {
      return response('{"error":"unavailable"}', 503);
    }
  },
};
