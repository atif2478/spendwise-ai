// Forwards the app's Gemini requests and adds the API key on the server, so the
// key is never inside the app. Nothing is logged or stored.
//
// Secrets (set with `npx wrangler secret put NAME`):
//   GEMINI_API_KEY  your Google AI Studio key
//   APP_TOKEN       any long random string; the app sends the same one
//
// APP_TOKEN only discourages casual misuse: it ships inside the app, so it can be
// extracted. The rate limit, model list and size limit below are what bound abuse.

const PATH = /^\/v1beta\/models\/([a-z0-9.-]+):(generateContent|streamGenerateContent)$/;
const MAX_BYTES = 200_000;

const fail = (status, message) =>
  new Response(JSON.stringify({ error: { code: status, message } }), {
    status, headers: { 'content-type': 'application/json' },
  });

/** Compares without revealing, through timing, how much matched. */
async function same(a, b) {
  const enc = new TextEncoder();
  const [x, y] = await Promise.all([a, b].map((s) => crypto.subtle.digest('SHA-256', enc.encode(s))));
  const p = new Uint8Array(x), q = new Uint8Array(y);
  let diff = 0;
  for (let i = 0; i < p.length; i++) diff |= p[i] ^ q[i];
  return diff === 0;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const match = PATH.exec(url.pathname);
    if (request.method !== 'POST' || !match) return fail(404, 'Not found');
    if (!env.APP_TOKEN || !env.GEMINI_API_KEY) return fail(500, 'Proxy is not configured');
    if (!(await same(request.headers.get('x-app-token') ?? '', env.APP_TOKEN))) return fail(401, 'Bad app token');

    const [, model, method] = match;
    const allowed = (env.ALLOWED_MODELS ?? '').split(',').map((s) => s.trim());
    if (!allowed.includes(model)) return fail(404, 'Model not allowed');

    if (env.LIMITER) {
      const key = request.headers.get('cf-connecting-ip') ?? 'unknown';
      if (!(await env.LIMITER.limit({ key })).success) return fail(429, 'Too many requests');
    }

    const body = await request.text();
    if (body.length > MAX_BYTES) return fail(413, 'Request too large');

    const target = `https://generativelanguage.googleapis.com/v1beta/models/${model}:${method}` +
      (method === 'streamGenerateContent' ? '?alt=sse' : '');
    const reply = await fetch(target, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-goog-api-key': env.GEMINI_API_KEY },
      body,
    });
    return new Response(reply.body, {
      status: reply.status,
      headers: { 'content-type': reply.headers.get('content-type') ?? 'application/json', 'cache-control': 'no-store' },
    });
  },
};
