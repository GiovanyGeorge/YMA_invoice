/**
 * YMA — Data Bridge (Phase 4)
 *
 * Bridges Supabase service modules with the legacy IIFE UI in index.html.
 * Maintains an in-memory cache per session and enforces role-appropriate queries:
 * - Company: fetches only `products_catalog`, `sites`, `customers`, and `peek_next_invoice_number`.
 * - Admin: additionally fetches `products` (with cost_price) and `invoices` archive.
 *
 * Never reads/clears legacy localStorage keys.
 */

import * as ProductsSvc from './services/products.service.js';
import * as SitesSvc from './services/sites.service.js';
import * as InvoicesSvc from './services/invoices.service.js';
import * as ReportsSvc from './services/reports.service.js';
import * as SettingsSvc from './services/settings.service.js';
import { getSupabase } from './services/supabase.js';
import { getCurrentRole } from './auth-ui.js';

const _cache = {
  catalog: [],
  adminProducts: [],
  categories: [],
  sites: [],
  customers: [],
  invoices: [],
  laborSettings: { labor_cairo_default: 0, labor_outside_cairo_default: 0 },
  nextInvoiceNumber: '',
  loading: false,
  lastError: null
};

let _refreshPromise = null;

/**
 * Loads all data allowed for the authenticated role into the in-memory cache.
 */
export async function refreshAll(role = getCurrentRole()) {
  if (_refreshPromise) return _refreshPromise;

  _refreshPromise = (async () => {
    _cache.loading = true;
    _cache.lastError = null;

    try {
      const tasks = [
        ProductsSvc.fetchCatalog().then(rows => { _cache.catalog = rows; }),
        ProductsSvc.fetchCategories().then(rows => { _cache.categories = rows; }).catch(() => { _cache.categories = []; }),
        SettingsSvc.fetchLaborSettings().then(s => { _cache.laborSettings = s; }).catch(() => { _cache.laborSettings = { labor_cairo_default: 0, labor_outside_cairo_default: 0 }; }),
        SitesSvc.fetchSites().then(rows => { _cache.sites = rows; }),
        SitesSvc.fetchCustomers().then(rows => { _cache.customers = rows; }),
        InvoicesSvc.peekNextInvoiceNumber().then(num => { _cache.nextInvoiceNumber = num; })
      ];

      if (role === 'admin') {
        tasks.push(
          ProductsSvc.fetchAdminProducts().then(rows => { _cache.adminProducts = rows; }),
          InvoicesSvc.fetchAdminInvoices().then(rows => { _cache.invoices = rows; })
        );
      } else {
        _cache.adminProducts = [];
        _cache.invoices = [];
      }

      await Promise.all(tasks);
      return true;
    } catch (err) {
      _cache.lastError = err.message;
      throw err;
    } finally {
      _cache.loading = false;
      _refreshPromise = null;
    }
  })();

  return _refreshPromise;
}

export function clearCache() {
  _cache.catalog = [];
  _cache.adminProducts = [];
  _cache.categories = [];
  _cache.sites = [];
  _cache.customers = [];
  _cache.invoices = [];
  _cache.laborSettings = { labor_cairo_default: 0, labor_outside_cairo_default: 0 };
  _cache.nextInvoiceNumber = '';
  _cache.lastError = null;
}

export const dataBridge = {
  refreshAll,
  clearCache,

  // Synchronous cache readers (for existing synchronous renderers)
  getCatalog: () => _cache.catalog,
  getAdminProducts: () => _cache.adminProducts,
  getCategories: () => _cache.categories,
  getSites: () => _cache.sites,
  getCustomers: () => _cache.customers,
  getInvoices: () => _cache.invoices,
  getLaborSettings: () => _cache.laborSettings,
  getNextInvoiceNumber: () => _cache.nextInvoiceNumber,
  isLoading: () => _cache.loading,
  getLastError: () => _cache.lastError,

  // Async mutations
  async createProduct(payload) {
    const res = await ProductsSvc.createProduct(payload);
    await Promise.all([
      ProductsSvc.fetchAdminProducts().then(r => { _cache.adminProducts = r; }),
      ProductsSvc.fetchCatalog().then(r => { _cache.catalog = r; })
    ]);
    return res;
  },

  async updateProduct(id, payload) {
    const res = await ProductsSvc.updateProduct(id, payload);
    await Promise.all([
      ProductsSvc.fetchAdminProducts().then(r => { _cache.adminProducts = r; }),
      ProductsSvc.fetchCatalog().then(r => { _cache.catalog = r; })
    ]);
    return res;
  },

  async setProductActive(id, isActive) {
    const res = await ProductsSvc.setProductActive(id, isActive);
    await Promise.all([
      ProductsSvc.fetchAdminProducts().then(r => { _cache.adminProducts = r; }),
      ProductsSvc.fetchCatalog().then(r => { _cache.catalog = r; })
    ]);
    return res;
  },

  async createCategory(payload) {
    const res = await ProductsSvc.createCategory(payload);
    _cache.categories = await ProductsSvc.fetchCategories();
    return res;
  },

  async updateCategory(id, payload) {
    const res = await ProductsSvc.updateCategory(id, payload);
    await Promise.all([
      ProductsSvc.fetchCategories().then(r => { _cache.categories = r; }),
      ProductsSvc.fetchCatalog().then(r => { _cache.catalog = r; }),
      getCurrentRole() === 'admin'
        ? ProductsSvc.fetchAdminProducts().then(r => { _cache.adminProducts = r; })
        : Promise.resolve()
    ]);
    return res;
  },

  async setCategoryActive(id, isActive) {
    const res = await ProductsSvc.setCategoryActive(id, isActive);
    await Promise.all([
      ProductsSvc.fetchCategories().then(r => { _cache.categories = r; }),
      ProductsSvc.fetchCatalog().then(r => { _cache.catalog = r; })
    ]);
    return res;
  },

  async updateLaborSettings(payload) {
    const res = await SettingsSvc.updateLaborSettings(payload);
    _cache.laborSettings = res;
    return res;
  },

  async createSite(payload) {
    const created = await SitesSvc.createSite(payload);
    _cache.sites = await SitesSvc.fetchSites();
    _cache.customers = await SitesSvc.fetchCustomers();
    return created;
  },

  async updateSite(id, payload) {
    const updated = await SitesSvc.updateSite(id, payload);
    _cache.sites = await SitesSvc.fetchSites();
    _cache.customers = await SitesSvc.fetchCustomers();
    return updated;
  },

  async deleteSite(id) {
    await SitesSvc.deleteSite(id);
    _cache.sites = await SitesSvc.fetchSites();
  },

  async peekNextInvoiceNumber(year) {
    const num = await InvoicesSvc.peekNextInvoiceNumber(year);
    _cache.nextInvoiceNumber = num;
    return num;
  },

  async createInvoice(input) {
    const created = await InvoicesSvc.createInvoice(input);
    _cache.nextInvoiceNumber = await InvoicesSvc.peekNextInvoiceNumber();
    if (getCurrentRole() === 'admin') {
      _cache.invoices = await InvoicesSvc.fetchAdminInvoices();
    }
    return created;
  },

  async updateInvoice(id, input) {
    const updated = await InvoicesSvc.updateInvoice(id, input);
    if (getCurrentRole() === 'admin') {
      _cache.invoices = await InvoicesSvc.fetchAdminInvoices();
    }
    return updated;
  },

  async setInvoiceStatus(id, status) {
    const res = await InvoicesSvc.setInvoiceStatus(id, status);
    if (getCurrentRole() === 'admin') {
      _cache.invoices = await InvoicesSvc.fetchAdminInvoices();
    }
    return res;
  },

  async fetchFinancialReport(filters) {
    return await ReportsSvc.fetchFinancialReport(filters);
  },

  async clearAllBusinessData() {
    if (getCurrentRole() !== 'admin') {
      throw new Error('صلاحية المسؤول مطلوبة لمسح البيانات.');
    }
    const sb = getSupabase();
    const { data, error } = await sb.rpc('admin_clear_all_data');
    if (error) throw new Error(error.message || 'تعذر مسح البيانات من قاعدة البيانات.');
    await refreshAll(getCurrentRole());
    return data;
  }
};

window.__yma_data = dataBridge;
