/**
 * YMA — Supabase Client Singleton
 *
 * Loads configuration from /api/config and initializes the official
 * @supabase/supabase-js client via CDN (no build step required).
 *
 * Usage:
 *   import { getSupabase, initSupabase } from './services/supabase.js';
 *   await initSupabase();             // call once at app boot
 *   const sb = getSupabase();          // returns the initialized client
 */

let _client = null;
let _initPromise = null;

/**
 * Fetches /api/config and initialises a single Supabase client.
 * Safe to call multiple times — returns the same promise.
 * @returns {Promise<import('@supabase/supabase-js').SupabaseClient>}
 */
export function initSupabase() {
  if (_initPromise) return _initPromise;

  _initPromise = (async () => {
    // 1. Load config from Vercel serverless function
    let cfg;
    try {
      const res = await fetch('/api/config');
      if (!res.ok) {
        throw new Error(`Config endpoint returned ${res.status}`);
      }
      cfg = await res.json();
    } catch (err) {
      _initPromise = null; // allow retry
      throw new Error('فشل تحميل إعدادات الاتصال بالخادم. تأكد من الاتصال بالإنترنت.');
    }

    if (!cfg.SUPABASE_URL || !cfg.SUPABASE_PUBLISHABLE_KEY) {
      _initPromise = null;
      throw new Error('إعدادات الخادم غير مكتملة. تواصل مع مسؤول النظام.');
    }

    // 2. Load Supabase JS from CDN (esm.sh provides ES module builds)
    let createClient;
    try {
      const mod = await import('https://esm.sh/@supabase/supabase-js@2');
      createClient = mod.createClient;
    } catch (err) {
      _initPromise = null;
      throw new Error('فشل تحميل مكتبة الاتصال. تأكد من الاتصال بالإنترنت.');
    }

    // 3. Create the singleton client
    _client = createClient(cfg.SUPABASE_URL, cfg.SUPABASE_PUBLISHABLE_KEY, {
      auth: {
        persistSession: true,
        autoRefreshToken: true,
        detectSessionInUrl: false,
        storageKey: 'yma_sb_auth'
      }
    });

    return _client;
  })();

  return _initPromise;
}

/**
 * Returns the already-initialised Supabase client.
 * Throws if called before initSupabase() resolves.
 * @returns {import('@supabase/supabase-js').SupabaseClient}
 */
export function getSupabase() {
  if (!_client) {
    throw new Error('Supabase client not initialised. Call initSupabase() first.');
  }
  return _client;
}
