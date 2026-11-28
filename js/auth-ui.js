/**
 * YMA — Authentication UI & Role Guard
 *
 * Renders the login screen, manages auth state transitions,
 * and shows/hides role-based UI elements.
 *
 * This module is loaded as type="module" from index.html.
 * It orchestrates: initSupabase → check session → login or boot app.
 */

import { initSupabase } from './services/supabase.js';
import * as Auth from './services/auth.service.js';
import { refreshAll, clearCache } from './data-bridge.js';

// ─── Constants ───────────────────────────────────────────────────────
const ROLE_COMPANY = 'company';
const ROLE_ADMIN = 'admin';

// ─── State ───────────────────────────────────────────────────────────
let _currentProfile = null;
let _appBooted = false;
let _authPromise = null;

// ─── Public API ──────────────────────────────────────────────────────

/**
 * Returns the current user's profile (after auth completes).
 * @returns {{ id: string, full_name: string, role: string } | null}
 */
export function getCurrentProfile() {
  return _currentProfile;
}

/**
 * Returns the current role string ('company' | 'admin') or null.
 */
export function getCurrentRole() {
  return _currentProfile?.role ?? null;
}

/**
 * Returns true if current user is admin.
 */
export function isAdmin() {
  return _currentProfile?.role === ROLE_ADMIN;
}

// Expose role check for index.html navigation guard
window.__yma_isAdmin = () => isAdmin();

// ─── Boot ────────────────────────────────────────────────────────────

/**
 * Main entry point. Called from index.html on DOMContentLoaded.
 * Shows a loading splash, initialises Supabase, checks session,
 * then either shows login or boots the app.
 */
export async function initAuth() {
  _showSplash();

  try {
    await initSupabase();
  } catch (err) {
    _showFatalError(err.message);
    return;
  }

  // Listen for auth state changes (token refresh, sign-out from another tab)
  Auth.onAuthStateChange(async (event, session) => {
    if (event === 'SIGNED_OUT' || !session) {
      _currentProfile = null;
      _appBooted = false;
      clearCache();
      _showLogin();
      return;
    }

    if (event === 'SIGNED_IN' || event === 'TOKEN_REFRESHED' || event === 'INITIAL_SESSION') {
      if (!_appBooted && session) {
        await _handleAuthenticated();
      }
    }
  });

  // Check existing session
  const session = await Auth.getCurrentSession();
  if (session) {
    await _handleAuthenticated();
  } else {
    _showLogin();
  }
}

// ─── Login Screen ────────────────────────────────────────────────────

function _showLogin() {
  _hideSplash();
  _hideApp();

  let loginEl = document.getElementById('yma-login-screen');
  if (loginEl) {
    loginEl.style.display = 'flex';
    _setLoginLoading(false);
    _clearLoginError();
    const pwEl = document.getElementById('yma-login-password');
    if (pwEl) pwEl.value = '';
    return;
  }

  const existingLogoSrc = document.querySelector('.header-logo-img')?.src || '';

  // Build login screen
  loginEl = document.createElement('div');
  loginEl.id = 'yma-login-screen';
  loginEl.className = 'yma-login-screen';
  loginEl.innerHTML = `
    <div class="yma-login-card">
      <div class="yma-login-logo">
        <div class="yma-login-logo-box">
          ${existingLogoSrc
            ? `<img src="${existingLogoSrc}" alt="YMA Automation Engineering" class="yma-login-logo-img" />`
            : `<svg viewBox="0 0 24 24" width="40" height="40" fill="#082D50"><path d="M12 1L3 5v6c0 5.55 3.84 10.74 9 12 5.16-1.26 9-6.45 9-12V5l-9-4zm-2 16l-4-4 1.41-1.41L10 14.17l6.59-6.59L18 9l-8 8z"/></svg>`
          }
        </div>
      </div>
      <h2 class="yma-login-title">YMA Automation Engineering</h2>
      <p class="yma-login-subtitle">نظام إدارة الفواتير</p>

      <form id="yma-login-form" autocomplete="on" novalidate>
        <div class="yma-login-field">
          <label for="yma-login-email">البريد الإلكتروني</label>
          <input id="yma-login-email" type="email" name="email" autocomplete="email"
                 placeholder="example@yma.sa" required dir="ltr" />
        </div>

        <div class="yma-login-field">
          <label for="yma-login-password">كلمة المرور</label>
          <div class="yma-login-password-wrap">
            <input id="yma-login-password" type="password" name="password"
                   autocomplete="current-password" placeholder="••••••••" required dir="ltr" />
            <button type="button" id="yma-login-toggle-pw" class="yma-login-toggle-pw" aria-label="إظهار كلمة المرور">
              <svg id="yma-pw-icon-show" viewBox="0 0 24 24" width="20" height="20" fill="currentColor">
                <path d="M12 4.5C7 4.5 2.73 7.61 1 12c1.73 4.39 6 7.5 11 7.5s9.27-3.11 11-7.5c-1.73-4.39-6-7.5-11-7.5zM12 17c-2.76 0-5-2.24-5-5s2.24-5 5-5 5 2.24 5 5-2.24 5-5 5zm0-8c-1.66 0-3 1.34-3 3s1.34 3 3 3 3-1.34 3-3-1.34-3-3-3z"/>
              </svg>
              <svg id="yma-pw-icon-hide" viewBox="0 0 24 24" width="20" height="20" fill="currentColor" style="display:none">
                <path d="M12 7c2.76 0 5 2.24 5 5 0 .65-.13 1.26-.36 1.83l2.92 2.92c1.51-1.26 2.7-2.89 3.43-4.75-1.73-4.39-6-7.5-11-7.5-1.4 0-2.74.25-3.98.7l2.16 2.16C10.74 7.13 11.35 7 12 7zM2 4.27l2.28 2.28.46.46C3.08 8.3 1.78 10.02 1 12c1.73 4.39 6 7.5 11 7.5 1.55 0 3.03-.3 4.38-.84l.42.42L19.73 22 21 20.73 3.27 3 2 4.27zM7.53 9.8l1.55 1.55c-.05.21-.08.43-.08.65 0 1.66 1.34 3 3 3 .22 0 .44-.03.65-.08l1.55 1.55c-.67.33-1.41.53-2.2.53-2.76 0-5-2.24-5-5 0-.79.2-1.53.53-2.2zm4.31-.78l3.15 3.15.02-.16c0-1.66-1.34-3-3-3l-.17.01z"/>
              </svg>
            </button>
          </div>
        </div>

        <div id="yma-login-error" class="yma-login-error" style="display:none"></div>

        <button type="submit" id="yma-login-btn" class="yma-login-btn">
          <span id="yma-login-btn-text">تسجيل الدخول</span>
          <span id="yma-login-btn-spinner" class="yma-login-spinner" style="display:none"></span>
        </button>
      </form>

      <div class="yma-login-footer">
        <p>YMA Automation Engineering &copy; ${new Date().getFullYear()}</p>
      </div>
    </div>
  `;

  document.body.appendChild(loginEl);

  // ─── Event listeners ─────────────────────────────────────────
  const form = document.getElementById('yma-login-form');
  const emailInput = document.getElementById('yma-login-email');
  const pwInput = document.getElementById('yma-login-password');
  const toggleBtn = document.getElementById('yma-login-toggle-pw');

  // Toggle password visibility
  toggleBtn.addEventListener('click', () => {
    const isHidden = pwInput.type === 'password';
    pwInput.type = isHidden ? 'text' : 'password';
    document.getElementById('yma-pw-icon-show').style.display = isHidden ? 'none' : '';
    document.getElementById('yma-pw-icon-hide').style.display = isHidden ? '' : 'none';
  });

  // Form submit
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    _clearLoginError();

    const email = emailInput.value.trim();
    const password = pwInput.value;

    if (!email) {
      _showLoginError('يرجى إدخال البريد الإلكتروني.');
      emailInput.focus();
      return;
    }
    if (!password) {
      _showLoginError('يرجى إدخال كلمة المرور.');
      pwInput.focus();
      return;
    }

    _setLoginLoading(true);

    try {
      await Auth.signIn(email, password);
      // Auth state listener will handle the rest
      await _handleAuthenticated();
    } catch (err) {
      _showLoginError(err.message);
      _setLoginLoading(false);
    }
  });

  emailInput.focus();
}

function _hideLogin() {
  const el = document.getElementById('yma-login-screen');
  if (el) el.style.display = 'none';
}

function _showLoginError(msg) {
  const el = document.getElementById('yma-login-error');
  if (el) {
    el.textContent = msg;
    el.style.display = 'block';
  }
}

function _clearLoginError() {
  const el = document.getElementById('yma-login-error');
  if (el) {
    el.textContent = '';
    el.style.display = 'none';
  }
}

function _setLoginLoading(loading) {
  const btn = document.getElementById('yma-login-btn');
  const text = document.getElementById('yma-login-btn-text');
  const spinner = document.getElementById('yma-login-btn-spinner');
  if (btn) btn.disabled = loading;
  if (text) text.style.display = loading ? 'none' : '';
  if (spinner) spinner.style.display = loading ? 'inline-block' : 'none';
}

// ─── Splash Screen ───────────────────────────────────────────────────

function _showSplash() {
  let el = document.getElementById('yma-splash');
  if (el) { el.style.display = 'flex'; return; }

  el = document.createElement('div');
  el.id = 'yma-splash';
  el.className = 'yma-splash';
  el.innerHTML = `
    <div class="yma-splash-content">
      <div class="yma-login-spinner yma-splash-spinner"></div>
      <p>جارٍ تحميل النظام...</p>
    </div>
  `;
  document.body.appendChild(el);
}

function _hideSplash() {
  const el = document.getElementById('yma-splash');
  if (el) el.style.display = 'none';
}

function _showFatalError(msg) {
  _hideSplash();
  _hideApp();
  _hideLogin();

  let el = document.getElementById('yma-fatal-error');
  if (el) { el.querySelector('p').textContent = msg; el.style.display = 'flex'; return; }

  el = document.createElement('div');
  el.id = 'yma-fatal-error';
  el.className = 'yma-splash';
  el.innerHTML = `
    <div class="yma-splash-content">
      <svg viewBox="0 0 24 24" width="48" height="48" fill="#DC2626" style="margin-bottom:16px">
        <path d="M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm1 15h-2v-2h2v2zm0-4h-2V7h2v6z"/>
      </svg>
      <p>${msg}</p>
      <button onclick="location.reload()" style="margin-top:16px;padding:8px 24px;border:none;border-radius:8px;background:#F59E0B;color:#fff;font-weight:700;cursor:pointer;font-size:14px">إعادة المحاولة</button>
    </div>
  `;
  document.body.appendChild(el);
}

// ─── App Show / Hide ─────────────────────────────────────────────────

function _hideApp() {
  const container = document.querySelector('.app-container');
  if (container) container.style.display = 'none';
}

function _showApp() {
  const container = document.querySelector('.app-container');
  if (container) container.style.display = '';
}

// ─── Authenticated Flow ──────────────────────────────────────────────

async function _handleAuthenticated() {
  if (_authPromise) return _authPromise;

  _authPromise = (async () => {
    try {
      _currentProfile = await Auth.getCurrentProfile();

      if (!_currentProfile || (_currentProfile.role !== ROLE_ADMIN && _currentProfile.role !== ROLE_COMPANY)) {
        // User exists in auth but has no valid profile row — block access
        await Auth.signOut();
        _showLogin();
        _showLoginError('هذا الحساب غير مسجل في النظام أو صلاحيته غير صالحة. تواصل مع المسؤول.');
        return;
      }

      _hideLogin();
      _showSplash();
      try {
        await refreshAll(_currentProfile.role);
      } catch (dataErr) {
        _showFatalError(dataErr.message || 'تعذر تحميل بيانات النظام من قاعدة البيانات.');
        return;
      }

      _hideSplash();
      _applyRoleVisibility(_currentProfile.role);
      _injectUserInfo(_currentProfile);
      _showApp();

      // Boot the existing IIFE app if not yet booted
      if (!_appBooted) {
        _appBooted = true;
        if (typeof window.__yma_boot === 'function') {
          window.__yma_boot();
        }
      }
    } finally {
      _setLoginLoading(false);
      _authPromise = null;
    }
  })();

  return _authPromise;
}

// ─── Role Visibility ─────────────────────────────────────────────────

function _applyRoleVisibility(role) {
  // Admin-only sidebar items and sections
  document.querySelectorAll('[data-role-slot="admin"]').forEach(el => {
    el.style.display = (role === ROLE_ADMIN) ? '' : 'none';
  });

  // Admin-only view regions
  document.querySelectorAll('[data-role-region="admin"]').forEach(el => {
    el.style.display = (role === ROLE_ADMIN) ? '' : 'none';
  });
}

// ─── Inject user info & visible Sign Out button ─────────────────────

async function _performSignOut() {
  try {
    await Auth.signOut();
  } catch (e) {
    // signOut listener will handle UI
  }
  _currentProfile = null;
  _appBooted = false;
  clearCache();
  _showLogin();
}

function _injectUserInfo(profile) {
  const headerActions = document.querySelector('.header-actions');
  if (!headerActions) return;

  // Hide static pre-auth account chip
  const legacyChip = headerActions.querySelector('.account-chip');
  if (legacyChip) legacyChip.style.display = 'none';

  // Remove existing user-info if re-injecting
  const existing = document.getElementById('yma-user-info');
  if (existing) existing.remove();

  const wrap = document.createElement('div');
  wrap.id = 'yma-user-info';
  wrap.className = 'yma-user-info';

  const roleBadge = profile.role === ROLE_ADMIN ? 'مسؤول' : 'الشركة';
  const badgeColor = profile.role === ROLE_ADMIN ? '#F59E0B' : '#10B981';

  wrap.innerHTML = `
    <span class="yma-user-chip">
      <span class="yma-user-dot" style="background:${badgeColor}"></span>
      <span class="yma-user-name">${profile.full_name || roleBadge}</span>
      <span class="yma-user-role">(${roleBadge})</span>
    </span>
    <button id="yma-logout-btn" type="button" class="yma-logout-btn" title="تسجيل الخروج">
      <svg viewBox="0 0 24 24" width="15" height="15" fill="currentColor" aria-hidden="true">
        <path d="M17 7l-1.41 1.41L18.17 11H8v2h10.17l-2.58 2.58L17 17l5-5zM4 5h8V3H4c-1.1 0-2 .9-2 2v14c0 1.1.9 2 2 2h8v-2H4V5z"/>
      </svg>
      <span>تسجيل الخروج</span>
    </button>
  `;

  headerActions.prepend(wrap);
  document.getElementById('yma-logout-btn').addEventListener('click', _performSignOut);

  // Also ensure a visible Sign Out button in the sidebar footer
  const sidebarFooter = document.querySelector('.sidebar-footer');
  if (sidebarFooter) {
    const existingSideBtn = document.getElementById('yma-sidebar-logout-btn');
    if (existingSideBtn) existingSideBtn.remove();
    const sideBtn = document.createElement('button');
    sideBtn.id = 'yma-sidebar-logout-btn';
    sideBtn.type = 'button';
    sideBtn.className = 'yma-sidebar-logout-btn';
    sideBtn.innerHTML = `
      <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true">
        <path d="M17 7l-1.41 1.41L18.17 11H8v2h10.17l-2.58 2.58L17 17l5-5zM4 5h8V3H4c-1.1 0-2 .9-2 2v14c0 1.1.9 2 2 2h8v-2H4V5z"/>
      </svg>
      <span>تسجيل الخروج</span>
    `;
    sideBtn.addEventListener('click', _performSignOut);
    sidebarFooter.appendChild(sideBtn);
  }
}
