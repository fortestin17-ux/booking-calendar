// Writes env.js (window.__ENV) for the static page from build-time environment variables.
// Cloudflare Pages: build command `npm run build`, output directory `.`; set SUPABASE_URL and
// SUPABASE_ANON_KEY separately for Preview and Production. The anon key is public by design
// (data is protected by RLS); never put the service_role key here.
// Local: `SUPABASE_URL=... SUPABASE_ANON_KEY=... npm run build`, or copy env.example.js to env.js.
import { writeFileSync } from 'node:fs';

const env = {
  SUPABASE_URL: process.env.SUPABASE_URL || '',
  SUPABASE_ANON_KEY: process.env.SUPABASE_ANON_KEY || '',
  // Booking dashboard whose calendar queue feeds "📥 From Booking" (optional; the app has a default).
  BOOKING_API_URL: process.env.BOOKING_API_URL || '',
};

// Refuse to publish a server-only key: new-style secret keys (sb_secret_…) or a legacy JWT
// whose payload says role=service_role.
function isServerKey(key) {
  if (/^sb_secret_/.test(key)) return true;
  const payload = key.split('.')[1];
  if (!payload) return false;
  try { return JSON.parse(Buffer.from(payload, 'base64url').toString('utf8')).role === 'service_role'; }
  catch { return false; }
}
if (isServerKey(env.SUPABASE_ANON_KEY)) {
  console.error('write-env: SUPABASE_ANON_KEY is a server-only (service_role / secret) key — refusing to publish it.');
  process.exit(1);
}
if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
  // Names only (never values) so a missing or misspelled variable is visible in the build log.
  const seen = Object.keys(process.env).filter((k) => /supa/i.test(k));
  const where = process.env.CF_PAGES ? `Cloudflare Pages, branch ${process.env.CF_PAGES_BRANCH || '?'}` : 'local';
  console.warn(`write-env: SUPABASE_URL / SUPABASE_ANON_KEY not set (${where}) — env.js will be empty and the app runs on demo data.`);
  console.warn(`write-env: Supabase-related variables visible to this build: ${seen.length ? seen.join(', ') : 'none'}`);
}

writeFileSync('env.js', `window.__ENV = ${JSON.stringify(env, null, 2)};\n`);
console.log(`write-env: env.js written (${env.SUPABASE_URL ? new URL(env.SUPABASE_URL).host : 'no project'})`);
