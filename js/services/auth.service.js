/**
 * YMA — Authentication Service
 *
 * Wraps Supabase Auth and the profiles table.
 * No public signup. No client-side role assignment.
 *
 * Usage:
 *   import * as Auth from './services/auth.service.js';
 *   await Auth.signIn(email, password);
 *   const profile = await Auth.getCurrentProfile();
 *   Auth.onAuthStateChange((event, session) => { ... });
 */

import { getSupabase } from './supabase.js';

let _authListener = null;

// ─── Sign In ─────────────────────────────────────────────────────────
/**
 * @param {string} email
 * @param {string} password
 * @returns {Promise<{user: object, session: object}>}
 * @throws {Error} with Arabic message
 */
export async function signIn(email, password) {
  const sb = getSupabase();

  const { data, error } = await sb.auth.signInWithPassword({ email, password });

  if (error) {
    // Map common Supabase auth errors to Arabic messages
    const msg = _mapAuthError(error);
    throw new Error(msg);
  }

  return { user: data.user, session: data.session };
}

// ─── Sign Out ────────────────────────────────────────────────────────
export async function signOut() {
  const sb = getSupabase();
  const { error } = await sb.auth.signOut();
  if (error) {
    throw new Error('فشل تسجيل الخروج. حاول مرة أخرى.');
  }
}

// ─── Session Helpers ─────────────────────────────────────────────────
/**
 * @returns {Promise<object|null>} the current session or null
 */
export async function getCurrentSession() {
  const sb = getSupabase();
  const { data: { session }, error } = await sb.auth.getSession();
  if (error) return null;
  return session;
}

/**
 * @returns {Promise<object|null>} the current auth user or null
 */
export async function getCurrentUser() {
  const session = await getCurrentSession();
  return session?.user ?? null;
}

// ─── Profile (role) ──────────────────────────────────────────────────
/**
 * Fetches the profile row for the currently authenticated user.
 * Returns null if no session or no matching profile row.
 * @returns {Promise<{id:string, full_name:string, role:string}|null>}
 */
export async function getCurrentProfile() {
  const user = await getCurrentUser();
  if (!user) return null;

  const sb = getSupabase();
  const { data, error } = await sb
    .from('profiles')
    .select('id, full_name, role')
    .eq('id', user.id)
    .single();

  if (error || !data) return null;
  return data;
}

// ─── Auth State Listener ────────────────────────────────────────────
/**
 * Registers a single global auth state listener.
 * Calling again replaces the previous listener (prevents duplicates).
 * @param {(event:string, session:object|null) => void} callback
 */
export function onAuthStateChange(callback) {
  // Unsubscribe from previous listener if any
  if (_authListener) {
    _authListener.subscription.unsubscribe();
    _authListener = null;
  }

  const sb = getSupabase();
  const { data } = sb.auth.onAuthStateChange((event, session) => {
    callback(event, session);
  });

  _authListener = data;
}

// ─── Error mapping ──────────────────────────────────────────────────
function _mapAuthError(error) {
  const code = error?.code || '';
  const message = (error?.message || '').toLowerCase();

  if (message.includes('invalid login credentials') || code === 'invalid_credentials') {
    return 'البريد الإلكتروني أو كلمة المرور غير صحيحة.';
  }
  if (message.includes('email not confirmed')) {
    return 'لم يتم تأكيد البريد الإلكتروني بعد.';
  }
  if (message.includes('too many requests') || code === 'over_request_rate_limit') {
    return 'محاولات كثيرة. انتظر قليلاً ثم حاول مرة أخرى.';
  }
  if (message.includes('network') || message.includes('fetch')) {
    return 'خطأ في الاتصال بالشبكة. تحقق من اتصال الإنترنت.';
  }

  return error?.message || 'حدث خطأ غير متوقع. حاول مرة أخرى.';
}
