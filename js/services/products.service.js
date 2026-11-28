/**
 * YMA — Products & Catalog Service
 *
 * - Company & Admin read active selling prices from `products_catalog` (no cost_price).
 * - Admin only reads/writes `products` (including cost_price & is_active).
 * - Permanent deletion is disallowed; use setProductActive(id, false).
 */

import { getSupabase } from './supabase.js';

/**
 * Fetches active catalog products (no cost_price exposed).
 * Safe for both Company and Admin roles.
 */
export async function fetchCatalog() {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('products_catalog')
    .select('id, name, selling_price, description, is_active')
    .order('name', { ascending: true });

  if (error) {
    throw new Error('تعذر تحميل دليل الأصناف: ' + error.message);
  }

  return (data || []).map(row => ({
    id: row.id,
    name: row.name,
    price: Number(row.selling_price),
    selling_price: Number(row.selling_price),
    description: row.description || '',
    is_active: row.is_active !== false
  }));
}

/**
 * Fetches full product list including cost_price and inactive items.
 * Admin only (enforced by Supabase RLS).
 */
export async function fetchAdminProducts() {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('products')
    .select('id, name, cost_price, selling_price, description, is_active, created_at, updated_at')
    .order('name', { ascending: true });

  if (error) {
    throw new Error('تعذر تحميل الأصناف: ' + error.message);
  }

  return (data || []).map(row => ({
    id: row.id,
    name: row.name,
    cost_price: Number(row.cost_price),
    price: Number(row.selling_price),
    selling_price: Number(row.selling_price),
    description: row.description || '',
    is_active: row.is_active !== false,
    created_at: row.created_at,
    updated_at: row.updated_at
  }));
}

/**
 * Creates a new product (Admin only).
 */
export async function createProduct({ name, cost_price, selling_price, description = '', is_active = true }) {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('products')
    .insert({
      name: String(name).trim(),
      cost_price: Number(cost_price),
      selling_price: Number(selling_price),
      description: String(description || '').trim(),
      is_active: Boolean(is_active)
    })
    .select('id, name, cost_price, selling_price, description, is_active')
    .single();

  if (error) {
    throw new Error('تعذر إضافة الصنف: ' + error.message);
  }
  return data;
}

/**
 * Updates an existing product (Admin only).
 */
export async function updateProduct(id, { name, cost_price, selling_price, description = '', is_active = true }) {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('products')
    .update({
      name: String(name).trim(),
      cost_price: Number(cost_price),
      selling_price: Number(selling_price),
      description: String(description || '').trim(),
      is_active: Boolean(is_active)
    })
    .eq('id', id)
    .select('id, name, cost_price, selling_price, description, is_active')
    .single();

  if (error) {
    throw new Error('تعذر تحديث الصنف: ' + error.message);
  }
  return data;
}

/**
 * Activates or deactivates a product (Admin only).
 * Permanent deletion is blocked by database policy.
 */
export async function setProductActive(id, is_active) {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('products')
    .update({ is_active: Boolean(is_active) })
    .eq('id', id)
    .select('id, is_active')
    .single();

  if (error) {
    throw new Error('تعذر تغيير حالة الصنف: ' + error.message);
  }
  return data;
}
