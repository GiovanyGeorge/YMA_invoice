/**
 * YMA — Financial Reports Service (Admin only)
 *
 * Calls `get_financial_report` SECURITY DEFINER RPC in Supabase.
 * - Enforced at database level via `public.is_admin()`.
 * - Excludes cancelled invoices automatically.
 * - Computes product-only profit from non-null `cost_price_snapshot`
 *   and reports `uncosted_items_count` separately.
 */

import { getSupabase } from './supabase.js';

/**
 * Fetches the Admin financial report from Supabase.
 * @param {Object} filters
 * @param {string|null} filters.dateFrom - YYYY-MM-DD or null
 * @param {string|null} filters.dateTo - YYYY-MM-DD or null
 * @param {string|null} filters.customerId - UUID or null
 * @param {string|null} filters.siteId - UUID or null
 */
export async function fetchFinancialReport({
  dateFrom = null,
  dateTo = null,
  customerId = null,
  siteId = null
} = {}) {
  const sb = getSupabase();
  const { data, error } = await sb.rpc('get_financial_report', {
    p_date_from: dateFrom || null,
    p_date_to: dateTo || null,
    p_customer_id: customerId || null,
    p_site_id: siteId || null
  });

  if (error) {
    throw new Error('تعذر تحميل التقرير المالي: ' + error.message);
  }

  return {
    invoice_count: Number(data?.invoice_count || 0),
    total_supplies_before_vat: Number(data?.total_supplies_before_vat || 0),
    total_vat: Number(data?.total_vat || 0),
    total_labor: Number(data?.total_labor || 0),
    total_invoice_value: Number(data?.total_invoice_value || 0),
    average_invoice_value: Number(data?.average_invoice_value || 0),
    product_profit: Number(data?.product_profit || 0),
    uncosted_items_count: Number(data?.uncosted_items_count || 0),
    monthly: Array.isArray(data?.monthly) ? data.monthly : [],
    top_customers: Array.isArray(data?.top_customers) ? data.top_customers : [],
    top_sites: Array.isArray(data?.top_sites) ? data.top_sites : []
  };
}
