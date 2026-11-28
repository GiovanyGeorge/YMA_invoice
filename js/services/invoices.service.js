/**
 * YMA — Invoices Service
 *
 * - Invoice creation uses `create_invoice_with_items` RPC (server-side catalog prices,
 *   atomic numbering, VAT/labor validation, and audit logging).
 * - Invoice numbering preview uses `peek_next_invoice_number` RPC.
 * - Archive read, update, and status changes are Admin-only (enforced by RLS & RPC).
 */

import { getSupabase } from './supabase.js';

/**
 * Peeks at the next sequential invoice number (YMA-YYYY-NNNN) without consuming it.
 */
export async function peekNextInvoiceNumber(year = new Date().getFullYear()) {
  const sb = getSupabase();
  const { data, error } = await sb.rpc('peek_next_invoice_number', { p_year: year });
  if (error) {
    throw new Error('تعذر جلب رقم الفاتورة التالي: ' + error.message);
  }
  return data;
}

/**
 * Builds the RPC payload for create/update invoice RPCs.
 * Note: For catalog items (`product_id` present) on creation, price is NOT trusted
 * by the server — `create_invoice_with_items` fetches selling_price & cost_price from DB.
 */
export function buildInvoiceRpcPayload(input) {
  const items = (input.items || []).map(item => {
    const base = {
      quantity: Number(item.qty ?? item.quantity ?? 1)
    };
    if (item.id && /^[0-9a-f-]{36}$/i.test(String(item.id))) {
      base.id = item.id;
    }
    if (item.product_id) {
      base.product_id = item.product_id;
      // Preserve explicit admin price overrides only when editing an existing item
      if (base.id && item.price !== undefined) {
        base.selling_price_snapshot = Number(item.price);
      }
      if (base.id && item.name) {
        base.product_name_snapshot = String(item.name).trim();
      }
    } else {
      base.product_id = null;
      base.product_name_snapshot = String(item.name ?? item.product_name_snapshot ?? '').trim();
      base.selling_price_snapshot = Number(item.price ?? item.selling_price_snapshot ?? 0);
    }
    return base;
  });

  const payload = {
    invoice_date: input.date,
    customer_id: input.customer_id || null,
    site_id: input.site_id || null,
    site_name: String(input.siteName || '').trim(),
    client_name: String(input.clientName || '').trim(),
    notes: String(input.notes || ''),
    approval_name: String(input.approvalName || '').trim(),
    approval_font: input.approvalFont || 'ruqaa',
    show_stamp: input.showStamp !== false,
    labor: Number(input.labor || 0),
    tax_enabled: Boolean(input.taxEnabled),
    items
  };

  if (input.invoiceNumber && String(input.invoiceNumber).trim()) {
    payload.invoice_number = String(input.invoiceNumber).trim();
  }

  return payload;
}

/**
 * Normalizes a Supabase invoice record into the shape expected by the A4 renderer and UI.
 */
export function normalizeInvoiceRecord(row) {
  if (!row) return null;
  const items = (row.items || row.invoice_items || [])
    .slice()
    .sort((a, b) => (a.sort_order || 0) - (b.sort_order || 0))
    .map(it => ({
      id: it.id || null,
      product_id: it.product_id || null,
      name: it.product_name_snapshot,
      qty: Number(it.quantity),
      price: Number(it.selling_price_snapshot),
      total: Number(it.line_total)
    }));

  return {
    id: row.id,
    invoiceNumber: row.invoice_number,
    date: row.invoice_date,
    customer_id: row.customer_id || null,
    site_id: row.site_id || null,
    siteName: row.site_name_snapshot,
    clientName: row.client_name_snapshot || '',
    notes: row.notes || '',
    approvalName: row.approval_name || '',
    approvalFont: row.approval_font || 'ruqaa',
    showStamp: row.show_stamp !== false,
    items,
    subtotal: Number(row.subtotal),
    labor: Number(row.labor || 0),
    taxEnabled: Boolean(row.tax_enabled),
    taxRate: Number(row.tax_rate || 14),
    tax: Number(row.tax || 0),
    preLabor: Number(row.pre_labor),
    grandTotal: Number(row.grand_total),
    status: row.status || 'active',
    createdAt: row.created_at ? new Date(row.created_at).getTime() : Date.now(),
    updatedAt: row.updated_at ? new Date(row.updated_at).getTime() : Date.now()
  };
}

/**
 * Creates a new invoice atomically via `create_invoice_with_items`.
 */
export async function createInvoice(input) {
  const sb = getSupabase();
  const payload = buildInvoiceRpcPayload(input);
  const { data, error } = await sb.rpc('create_invoice_with_items', { p_payload: payload });
  if (error) {
    throw new Error('تعذر حفظ الفاتورة: ' + error.message);
  }
  return normalizeInvoiceRecord(data);
}

/**
 * Updates an existing invoice atomically via `update_invoice_with_items` (Admin only).
 */
export async function updateInvoice(invoiceId, input) {
  const sb = getSupabase();
  const payload = buildInvoiceRpcPayload(input);
  const { data, error } = await sb.rpc('update_invoice_with_items', {
    p_invoice_id: invoiceId,
    p_payload: payload
  });
  if (error) {
    throw new Error('تعذر تحديث الفاتورة: ' + error.message);
  }
  return normalizeInvoiceRecord(data);
}

/**
 * Soft-cancels or restores an invoice via `set_invoice_status` (Admin only).
 */
export async function setInvoiceStatus(invoiceId, status) {
  const sb = getSupabase();
  const { data, error } = await sb.rpc('set_invoice_status', {
    p_invoice_id: invoiceId,
    p_status: status
  });
  if (error) {
    throw new Error('تعذر تحديث حالة الفاتورة: ' + error.message);
  }
  return data;
}

/**
 * Fetches all invoices with line items (Admin only — Company role is blocked by RLS).
 */
export async function fetchAdminInvoices() {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('invoices')
    .select(`
      id, invoice_number, invoice_date, customer_id, site_id,
      site_name_snapshot, client_name_snapshot, notes,
      approval_name, approval_font, show_stamp,
      subtotal, labor, tax_enabled, tax_rate, tax, pre_labor, grand_total,
      status, created_at, updated_at,
      invoice_items (
        id, product_id, sort_order, product_name_snapshot,
        quantity, selling_price_snapshot, line_total
      )
    `)
    .order('created_at', { ascending: false });

  if (error) {
    throw new Error('تعذر تحميل أرشيف الفواتير: ' + error.message);
  }

  return (data || []).map(normalizeInvoiceRecord);
}
