import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.116.0';

/* "Link my recovery email": the verification mail returns here with ?code=... Capture that one-time code NOW,
   before the main client below (detectSessionInUrl) can consume or strip it. Only honoured when this browser
   started a request in the last 30 minutes (lv_link_pending); finishRecoveryLink() completes it after sign-in. */
const LINK_PENDING_KEY = 'lv_link_pending';
const linkReturn = (function () {
  try {
    const pend = Number(localStorage.getItem(LINK_PENDING_KEY)) || 0;
    if (!pend || Date.now() - pend > 30 * 60 * 1000) return null;
    const q = new URLSearchParams(location.search), h = new URLSearchParams(location.hash.replace(/^#/, ''));
    const code = q.get('code'), err = h.get('error_description') || q.get('error_description') || h.get('error_code');
    if (!code && !err) return null;
    localStorage.removeItem(LINK_PENDING_KEY);
    /* Take the code out of the address bar before the main client starts: with detectSessionInUrl it would try to
       exchange it with ITS verifier, fail, and drop the signed-in session (supabase-js removes the old session
       after a failed URL login). The code is kept here and used by finishRecoveryLink(). */
    ['code', 'error', 'error_code', 'error_description'].forEach((k) => q.delete(k));
    history.replaceState(history.state, '', location.pathname + (q.toString() ? '?' + q.toString() : ''));
    return { code, err };
  } catch (_) { return null; }
})();

const env = window.__ENV || {};
const supabaseUrl = env.SUPABASE_URL || env.VITE_SUPABASE_URL || '';
const supabaseAnonKey = env.SUPABASE_ANON_KEY || env.VITE_SUPABASE_ANON_KEY || '';

export const supabase = supabaseUrl && supabaseAnonKey
  ? createClient(supabaseUrl, supabaseAnonKey, {
      auth: {
        persistSession: true,
        autoRefreshToken: true,
        detectSessionInUrl: true,
        flowType: 'pkce',
        storage: window.localStorage,
        storageKey: 'booking-calendar-auth'
      },
      // Calendar objects live in the public schema.
      db: { schema: 'public' },
      global: {
        headers: { 'x-application-name': 'booking-calendar' }
      }
    })
  : null;

// Super admin (also enforced by the Booking database: always ADMIN, cannot be demoted).
const ADMIN_EMAIL = '';

/* Accounts and roles are Calendar's own (public.profiles, 0013): get_my_access() returns the
   signed-in user's profile, login_email() turns a username into its email. Accounts are managed in
   Settings → Staff accounts (functions/api/users.js). */

// Account role → this app's user model. The calendar has no separate MANAGER account:
// a manager is a STAFF user with master permissions (effectiveRole() reports MANAGER).
function toDashboardUser(p) {
  const role = String(p.role || 'STAFF').toUpperCase();
  const name = p.displayName || p.display_name || p.username || (p.email || '').split('@')[0] || 'User';
  const code = p.letterCode || p.letter_code || '';
  return {
    id: p.username || p.email,
    uid: p.id,
    email: (p.email || '').toLowerCase(),
    name,
    initial: (code || name[0] || 'U').toUpperCase(),
    baseRole: role === 'ADMIN' ? 'ADMIN' : 'STAFF',
    perms: defaultPerms(role === 'STAFF' ? 'STAFF' : 'ADMIN'),
    bookingRole: role
  };
}

async function requireClient() {
  if (!supabase) throw new Error('Supabase is not configured. Set SUPABASE_URL and SUPABASE_ANON_KEY.');
  return supabase;
}

// The signed-in user's profile from Booking. Signs out and throws for inactive or unknown accounts.
async function loadAccess(client) {
  const { data, error } = await client.rpc('get_my_access');
  if (error) throw error;
  if (!data || !data.isActive) {
    // Leave a trace for the admins (Settings → Access requests) before signing out. Best effort:
    // the function exists once the migrations in supabase/migrations have been applied.
    try { await client.rpc('request_access'); } catch (_) { /* ignore */ }
    await client.auth.signOut();
    const e = new Error('This account is not active. Ask an administrator to enable it.');
    e.code = 'account_disabled';
    throw e;
  }
  return toDashboardUser(data);
}

// Accepts a username (e.g. "alex") or an email.
async function resolveLoginEmail(client, login) {
  const value = String(login || '').trim();
  if (!value || value.includes('@')) return value;
  const { data } = await client.rpc('login_email', { p_login: value });
  return data || '';
}

async function signInWithPassword(login, password) {
  const client = await requireClient();
  const email = await resolveLoginEmail(client, login);
  // Unknown usernames get the same message as a wrong password.
  if (!email) throw new Error('Invalid login credentials');
  const { error } = await client.auth.signInWithPassword({ email, password });
  if (error) throw error;
  return loadAccess(client);
}

async function signInWithGoogle() {
  const client = await requireClient();
  const { error } = await client.auth.signInWithOAuth({
    provider: 'google',
    options: { redirectTo: window.location.origin + window.location.pathname }
  });
  if (error) throw error;
}

/* Creates a Calendar auth account. It grants NO Calendar
   access: get_my_access() has no active profile for it, so sign-in is refused until an admin
   creates/enables the account in the Booking dashboard. Resolves 'confirm' when the email must be
   confirmed first, 'pending' when the account is live and waiting for approval. */
async function signUp(name, email, password, lang) {
  const client = await requireClient();
  const { data, error } = await client.auth.signUp({
    email, password,
    options: { data: { full_name: name, lang: lang || 'en' }, emailRedirectTo: window.location.origin + window.location.pathname }
  });
  if (error) {
    const err = new Error(error.message);
    if (/registered|exists/i.test(error.message)) err.code = 'email_registered';
    throw err;
  }
  // Supabase hides duplicates by returning a user with no identities.
  if (data.user && Array.isArray(data.user.identities) && !data.user.identities.length) {
    const err = new Error('User already registered');
    err.code = 'email_registered';
    throw err;
  }
  if (!data.session) return 'confirm'; // the request is filed at their first sign-in (loadAccess)
  // Signed in straight away: leave an access request for the admins, then sign out.
  try { await client.rpc('request_access'); } catch (_) { /* ignore */ }
  await client.auth.signOut();
  return 'pending';
}

/* Username-only sign-up, entirely in the browser (no server key): Supabase Auth needs an email, so the
   account gets a hidden stand-in address <uuid>@users.noemail.invalid (.invalid: nobody can receive mail
   there). It signs up (email confirmation is off for this project, so a session comes back), files the
   access request, and signs out. No access until an admin approves it. Resolves 'pending'.
   Errors carry .code (username_taken, invalid_username, weak_password, ...). */
const STANDIN_DOMAIN = 'users.noemail.invalid';
async function signUpUsername(name, username, password) {
  const client = await requireClient();
  const un = String(username || '').trim();
  const fail = (code, msg) => { const e = new Error(msg || code); e.code = code; return e; };
  if (!/^[A-Za-z0-9가-힣._-]{2,32}$/.test(un)) throw fail('invalid_username');
  if (String(password || '').length < 6) throw fail('weak_password');
  const { data: free } = await client.rpc('username_available', { p_username: un });
  if (free === false) throw fail('username_taken');
  const email = `${crypto.randomUUID()}@${STANDIN_DOMAIN}`;
  const { data, error } = await client.auth.signUp({
    email, password, options: { data: { full_name: String(name || '').trim(), username_requested: un } }
  });
  if (error) throw fail(error.status === 429 || /rate|seconds/i.test(error.message || '') ? 'too_many_attempts' : 'create_failed', error.message);
  if (!data.session) throw fail('create_failed', 'Sign-up needs email confirmation, which a hidden address cannot do.');
  try { await client.rpc('request_access'); } catch (_) { /* ignore */ }
  await client.auth.signOut();
  return 'pending';
}

// Admin/manager: sign-ups waiting for an active Booking profile. Empty when 0011 is not applied yet.
async function listAccessRequests() {
  const client = await requireClient();
  const { data, error } = await client.rpc('list_access_requests');
  if (error) {
    if (/does not exist|schema cache|PGRST202|42883/i.test((error.code || '') + ' ' + (error.message || ''))) return null;
    throw error;
  }
  return data || [];
}

// Staff accounts (0014): the signed-in admin/manager's own session; the database enforces who may do what.
async function listAccounts() {
  const client = await requireClient();
  const { data, error } = await client.rpc('list_accounts');
  if (error) throw error;
  return data || [];
}
async function updateAccount(id, f) {
  const client = await requireClient();
  const { error } = await client.rpc('update_account', {
    p_id: id, p_display_name: f.displayName ?? null, p_role: f.role ?? null,
    p_letter_code: f.letterCode ?? null, p_is_active: f.isActive ?? null });
  if (error) throw error;
}
async function approveRequest(userId, f = {}) {
  const client = await requireClient();
  const { error } = await client.rpc('approve_request', {
    p_user: userId, p_role: f.role || 'STAFF', p_username: f.username ?? null,
    p_display_name: f.displayName ?? null, p_letter_code: f.letterCode ?? null });
  if (error) throw error;
}
async function removeAccount(id) {
  const client = await requireClient();
  const { error } = await client.rpc('remove_account', { p_id: id });
  if (error) throw error;
}

async function dismissAccessRequest(userId) {
  const client = await requireClient();
  const { error } = await client.rpc('dismiss_access_request', { p_user: userId });
  if (error) throw error;
}

async function resetPassword(login) {
  const client = await requireClient();
  const email = await resolveLoginEmail(client, login);
  // Say nothing about whether the account exists.
  if (!email) return;
  // A username-only account has a hidden address nobody can read: say so instead of mailing it.
  if (/@users\.noemail\.invalid$/i.test(email)) { const e = new Error('no email'); e.code = 'no_email'; throw e; }
  const { error } = await client.auth.resetPasswordForEmail(email, {
    // ?lv_recovery=1 tells the page to open "Set a new password" after the link signs the user in.
    redirectTo: window.location.origin + window.location.pathname + '?lv_recovery=1'
  });
  if (error) throw error;
}

// Resumes an existing session (reload, Google redirect, reset link); null when signed out.
async function getDashboardUser() {
  const client = await requireClient();
  const { data, error } = await client.auth.getSession();
  if (error) throw error;
  if (!data.session) return null;
  return loadAccess(client);
}

// Staff list for pickers and Settings › Permissions. Booking's RLS lets admins (and user
// managers) read other profiles; everyone else only sees themselves.
async function loadStaff(me) {
  const client = await requireClient();
  const { data, error } = await client.from('profiles')
    .select('id, email, username, display_name, role, letter_code, is_active')
    .eq('is_active', true)
    .order('display_name');
  if (error || !data || !data.length) return me ? [me] : [];
  return data.map(toDashboardUser);
}

async function updatePassword(password) {
  const client = await requireClient();
  const { error } = await client.auth.updateUser({ password });
  if (error) throw error;
}

// event: SIGNED_IN, SIGNED_OUT, PASSWORD_RECOVERY, TOKEN_REFRESHED, USER_UPDATED …
function onAuthChange(callback) {
  if (!supabase) return () => {};
  const { data } = supabase.auth.onAuthStateChange((event, session) => callback(event, session));
  return () => data.subscription.unsubscribe();
}

async function signOut() {
  if (!supabase) return;
  await supabase.auth.signOut();
}

/* ── Bookings (public.bookings) ─────────────────────────────────────────────
   Each booking is stored as-is in raw_data; a few columns are copied out for
   filtering, ownership (RLS) and the conflict check. `_updatedAt` on a loaded
   booking is the version it was read at: saving only succeeds if nobody else has
   saved it since. Fields starting with "_" are screen-only and never stored. */
const PAGE = 1000;

async function fetchBookings(from, to) {
  const client = await requireClient();
  const rows = [];
  for (let offset = 0; ; offset += PAGE) {
    const { data, error } = await client
      .from('bookings')
      .select('row_uid, raw_data, updated_at')
      .is('deleted_at', null)
      .gte('service_date', from)
      .lte('service_date', to)
      .order('service_date', { ascending: true })
      .order('row_uid', { ascending: true })
      .range(offset, offset + PAGE - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (!data || data.length < PAGE) break;
  }
  return rows.map((row) => ({ ...(row.raw_data || {}), rowUid: row.row_uid, _updatedAt: row.updated_at }));
}

function bookingRow(b) {
  const raw = {};
  for (const [k, v] of Object.entries(b)) if (!k.startsWith('_')) raw[k] = v;
  return {
    row_uid: b.rowUid,
    service_date: b.serviceDate || null,
    calendar_id: b.calendarId || null,
    stage: b.stage || null,
    owner_code: b.createdBy || b.confirmerCode || b.quoterCode || null,
    raw_data: raw
  };
}

/**
 * Save bookings. Existing ones (with _updatedAt) are updated only if unchanged since
 * they were loaded; new ones are inserted. With { force: true } (import) rows are
 * upserted without the check. Returns { saved, conflicts, errors } (lists of rowUids /
 * { rowUid, message }); saved bookings get their new _updatedAt.
 */
async function saveBookings(list, { force = false } = {}) {
  const client = await requireClient();
  const out = { saved: [], conflicts: [], errors: [] };
  const items = (list || []).filter((b) => b && b.rowUid);
  if (force) {
    for (let i = 0; i < items.length; i += 500) {
      const chunk = items.slice(i, i + 500);
      const { data, error } = await client.from('bookings')
        .upsert(chunk.map((b) => ({ ...bookingRow(b), deleted_at: null })), { onConflict: 'row_uid' })
        .select('row_uid, updated_at');
      if (error) { chunk.forEach((b) => out.errors.push({ rowUid: b.rowUid, message: error.message })); continue; }
      const at = new Map((data || []).map((r) => [r.row_uid, r.updated_at]));
      chunk.forEach((b) => { if (at.has(b.rowUid)) { b._updatedAt = at.get(b.rowUid); out.saved.push(b.rowUid); } });
    }
    return out;
  }
  for (const b of items) {
    const row = bookingRow(b);
    const q = b._updatedAt
      ? client.from('bookings').update(row).eq('row_uid', b.rowUid).eq('updated_at', b._updatedAt).is('deleted_at', null)
      : client.from('bookings').insert(row);
    const { data, error } = await q.select('updated_at');
    if (error) {
      // 23505 = a booking with this row_uid already exists (created elsewhere meanwhile)
      if (error.code === '23505') out.conflicts.push(b.rowUid);
      else out.errors.push({ rowUid: b.rowUid, message: error.message });
    } else if (!data || !data.length) {
      out.conflicts.push(b.rowUid);   // changed or deleted by someone else, or not permitted
    } else {
      b._updatedAt = data[0].updated_at;
      out.saved.push(b.rowUid);
    }
  }
  return out;
}

// Soft delete: the row stays for history but no longer loads.
async function deleteBookings(rowUids) {
  const client = await requireClient();
  const ids = (rowUids || []).filter(Boolean);
  if (!ids.length) return { deleted: 0 };
  const { data, error } = await client.from('bookings')
    .update({ deleted_at: new Date().toISOString() })
    .in('row_uid', ids).is('deleted_at', null).select('row_uid');
  if (error) throw error;
  return { deleted: (data || []).length, missing: ids.length - (data || []).length };
}

/* ── Shared settings (public.app_settings): one JSON value per key ── */
async function fetchSettings() {
  const client = await requireClient();
  const { data, error } = await client.from('app_settings').select('key, value, updated_at');
  if (error) throw error;
  return Object.fromEntries((data || []).map((r) => [r.key, r.value]));
}

async function saveSetting(key, value) {
  const client = await requireClient();
  const { error } = await client.from('app_settings').upsert({ key, value }, { onConflict: 'key' });
  if (error) throw error;
}

/* ── Bookings pushed by the Booking dashboard (public.intake, 0009) ──
   Missing table (migration not run yet) reads as "no pushed bookings", never an error. */
const intakeMissing = (e) => e && (e.code === '42P01' || e.code === 'PGRST205' || e.code === 'PGRST202' || /does not exist|schema cache/i.test(e.message || ''));

async function fetchIntake() {
  const client = await requireClient();
  const { data, error } = await client.from('intake')
    .select('id, kv_key, booking_no, entry, received_at')
    .eq('status', 'pending').order('received_at', { ascending: true }).limit(500);
  if (error) { if (intakeMissing(error)) return []; throw error; }
  return data || [];
}

// Booking No + Booking's language of every pushed entry (any status), oldest first — lets
// bookings imported before summary languages existed recover the language they were written in.
async function fetchIntakeLangs() {
  const client = await requireClient();
  const rows = [], PAGE = 1000;
  for (let offset = 0; ; offset += PAGE) {
    const { data, error } = await client.from('intake')
      .select('taskId:entry->state->>taskId, lang:entry->state->>lang')
      .order('received_at', { ascending: true }).range(offset, offset + PAGE - 1);
    if (error) { if (intakeMissing(error)) return []; throw error; }
    rows.push(...(data || []));
    if (!data || data.length < PAGE) break;
  }
  return rows;
}

async function markIntake(ids, how, by) {
  const client = await requireClient();
  const list = (ids || []).filter((x) => x != null);
  if (!list.length) return;
  const { error } = await client.from('intake')
    .update({ status: how === 'dismissed' ? 'dismissed' : 'accepted', handled_at: new Date().toISOString(), handled_by: by || '', handled_as: how })
    .in('id', list).eq('status', 'pending');
  if (error && !intakeMissing(error)) throw error;
}

// Payment field definitions (public.payment_field_defs).
// the booking system's Settings adds/renames/deactivates rows there; this app reads them
// read-only to label and render the same dynamic fields. Missing table (migration not
// run yet) reads as "no custom fields", never an error — same convention as fetchIntake.
async function fetchPaymentFieldDefs() {
  const client = await requireClient();
  const { data, error } = await client.from('payment_field_defs')
    .select('id, key, label, kind, order_no').eq('active', true).order('order_no');
  if (error) { if (intakeMissing(error)) return []; throw error; }
  return data || [];
}

// Brand for the login screen, readable before sign-in (public_brand).
// null when the function is not there yet or the database cannot be reached.
async function fetchPublicBrand() {
  if (!supabase) return null;
  const { data, error } = await supabase.rpc('public_brand');
  if (error) return null;
  return data && typeof data === 'object' ? data : {};
}

async function intakeKeyStatus() {
  const client = await requireClient();
  const { data, error } = await client.rpc('intake_key_status');
  if (error) { if (intakeMissing(error)) return { missing: true }; throw error; }
  return data || { active: false };
}

async function intakeKeyCreate() {
  const client = await requireClient();
  const { data, error } = await client.rpc('intake_key_create');
  if (error) throw error;
  return data;
}

async function intakeKeyRevoke() {
  const client = await requireClient();
  const { error } = await client.rpc('intake_key_revoke');
  if (error) throw error;
}

// Import "Replace all": soft-delete every current booking, then save the file's rows.
async function replaceAllBookings(list) {
  const client = await requireClient();
  const { error } = await client.from('bookings')
    .update({ deleted_at: new Date().toISOString() }).is('deleted_at', null);
  if (error) throw error;
  return saveBookings(list, { force: true });
}

window.AppSupabase = {
  supabase,
  adminEmail: ADMIN_EMAIL,
  signInWithPassword,
  signInWithGoogle,
  signUp,
  signUpUsername,
  hasLinkReturn: !!linkReturn,
  listAccessRequests,
  dismissAccessRequest,
  listAccounts,
  updateAccount,
  approveRequest,
  removeAccount,
  resetPassword,
  getDashboardUser,
  loadStaff,
  updatePassword,
  onAuthChange,
  signOut,
  fetchBookings,
  saveBookings,
  deleteBookings,
  replaceAllBookings,
  fetchSettings,
  saveSetting,
  fetchIntake,
  fetchIntakeLangs,
  fetchPaymentFieldDefs,
  fetchPublicBrand,
  markIntake,
  intakeKeyStatus,
  intakeKeyCreate,
  intakeKeyRevoke,
};
