/**
 * YMA — Customers & Sites Service
 *
 * Manages normalized `customers` and `sites` tables in Supabase.
 * Accessible to both Company and Admin roles via RLS.
 */

import { getSupabase } from './supabase.js';

/**
 * Fetches all customers ordered by name.
 */
export async function fetchCustomers() {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('customers')
    .select('id, name, phone, notes, created_at, updated_at')
    .order('name', { ascending: true });

  if (error) {
    throw new Error('تعذر تحميل العملاء: ' + error.message);
  }
  return data || [];
}

/**
 * Finds an existing customer by trimmed name (case-insensitive) or creates one.
 * Returns customer id or null if name is empty.
 */
export async function findOrCreateCustomerByName(name) {
  const clean = String(name || '').trim();
  if (!clean) return null;

  const sb = getSupabase();
  const { data: existing, error: findErr } = await sb
    .from('customers')
    .select('id, name')
    .ilike('name', clean)
    .limit(1);

  if (!findErr && existing && existing.length > 0) {
    return existing[0].id;
  }

  const { data: created, error: createErr } = await sb
    .from('customers')
    .insert({ name: clean })
    .select('id')
    .single();

  if (createErr) {
    throw new Error('تعذر حفظ العميل: ' + createErr.message);
  }
  return created.id;
}

/**
 * Fetches all sites with their linked customer name.
 */
export async function fetchSites() {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('sites')
    .select('id, customer_id, name, phone, notes, created_at, updated_at, customer:customers(id, name)')
    .order('name', { ascending: true });

  if (error) {
    throw new Error('تعذر تحميل المواقع: ' + error.message);
  }

  return (data || []).map(row => ({
    id: row.id,
    customer_id: row.customer_id || null,
    name: row.name,
    clientName: row.customer?.name || '',
    phone: row.phone || '',
    notes: row.notes || ''
  }));
}

/**
 * Creates a new site and links/creates its customer if clientName is provided.
 */
export async function createSite({ name, clientName = '', phone = '', notes = '' }) {
  const sb = getSupabase();
  const customerId = await findOrCreateCustomerByName(clientName);

  const { data, error } = await sb
    .from('sites')
    .insert({
      customer_id: customerId,
      name: String(name).trim(),
      phone: String(phone || '').trim(),
      notes: String(notes || '').trim()
    })
    .select('id, customer_id, name, phone, notes, customer:customers(id, name)')
    .single();

  if (error) {
    throw new Error('تعذر إضافة الموقع: ' + error.message);
  }

  return {
    id: data.id,
    customer_id: data.customer_id || null,
    name: data.name,
    clientName: data.customer?.name || String(clientName || '').trim(),
    phone: data.phone || '',
    notes: data.notes || ''
  };
}

/**
 * Updates an existing site and its linked customer if clientName is provided.
 */
export async function updateSite(id, { name, clientName = '', phone = '', notes = '' }) {
  const sb = getSupabase();
  const customerId = await findOrCreateCustomerByName(clientName);

  const { data, error } = await sb
    .from('sites')
    .update({
      customer_id: customerId,
      name: String(name).trim(),
      phone: String(phone || '').trim(),
      notes: String(notes || '').trim()
    })
    .eq('id', id)
    .select('id, customer_id, name, phone, notes, customer:customers(id, name)')
    .single();

  if (error) {
    throw new Error('تعذر تحديث الموقع: ' + error.message);
  }

  return {
    id: data.id,
    customer_id: data.customer_id || null,
    name: data.name,
    clientName: data.customer?.name || String(clientName || '').trim(),
    phone: data.phone || '',
    notes: data.notes || ''
  };
}

/**
 * Deletes a site from the directory (historical invoice snapshots remain intact).
 */
export async function deleteSite(id) {
  const sb = getSupabase();
  const { error } = await sb
    .from('sites')
    .delete()
    .eq('id', id);

  if (error) {
    throw new Error('تعذر حذف الموقع: ' + error.message);
  }
}
