// Cloudflare Pages Function — POST /api/intake
// The Booking dashboard sends each submitted booking here, signed with the API key
// an administrator created in Calendar → Integrations:
//   X-App-Timestamp        unix seconds
//   X-App-Signature        v2=<hex HMAC-SHA256 of "<timestamp>.<raw body>">
//   X-App-Idempotency-Key  same value for a retry of the same send
//   body                     { "event": "booking.submitted" | "ping", "entry": { … } }
// The signature is checked in the database (public.intake_submit), so this function needs only the anon key
// and never sees the API key.

const json = (data, status = 200) => new Response(JSON.stringify(data), {
  status, headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' },
});

const STATUS = {
  no_key: 401, bad_signature: 401, stale_timestamp: 401, bad_timestamp: 400,
  too_large: 413, bad_json: 400, bad_payload: 400, bad_idempotency_key: 400,
};

export async function onRequestPost({ request, env }) {
  if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) return json({ ok: false, error: 'server_misconfigured' }, 500);
  const body = await request.text();
  if (body.length > 262144) return json({ ok: false, error: 'too_large' }, 413);

  let res;
  try {
    res = await fetch(`${env.SUPABASE_URL.replace(/\/+$/, '')}/rest/v1/rpc/intake_submit`, {
      method: 'POST',
      headers: { apikey: env.SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        p_body: body,
        p_ts: request.headers.get('X-App-Timestamp'),
        p_sig: request.headers.get('X-App-Signature'),
        p_idem: request.headers.get('X-App-Idempotency-Key'),
      }),
    });
  } catch {
    return json({ ok: false, error: 'database_unreachable' }, 502);
  }
  const out = await res.json().catch(() => null);
  if (!res.ok || !out) return json({ ok: false, error: 'intake_failed', status: res.status }, 502);
  return json(out, out.ok ? 200 : (STATUS[out.error] || 400));
}

export function onRequest() {
  return json({ ok: false, error: 'method_not_allowed', hint: 'POST a signed booking' }, 405);
}
