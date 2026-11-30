/**
 * YMA — Company & Labor Settings Service
 *
 * - Both Company and Admin can read `labor_cairo_default` and `labor_outside_cairo_default`.
 * - Admin only can update default labor prices (enforced by Supabase RLS).
 */

import { getSupabase } from './supabase.js';

export async function fetchLaborSettings() {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('company_settings')
    .select('labor_cairo_default, labor_outside_cairo_default')
    .eq('id', 1)
    .single();

  if (error) {
    throw new Error('تعذر تحميل إعدادات المصنعية: ' + error.message);
  }

  return {
    labor_cairo_default: Number(data?.labor_cairo_default || 0),
    labor_outside_cairo_default: Number(data?.labor_outside_cairo_default || 0)
  };
}

export async function updateLaborSettings({ labor_cairo_default, labor_outside_cairo_default }) {
  const sb = getSupabase();
  const { data, error } = await sb
    .from('company_settings')
    .update({
      labor_cairo_default: Number(labor_cairo_default),
      labor_outside_cairo_default: Number(labor_outside_cairo_default)
    })
    .eq('id', 1)
    .select('labor_cairo_default, labor_outside_cairo_default')
    .single();

  if (error) {
    throw new Error('تعذر حفظ أسعار المصنعية الافتراضية: ' + error.message);
  }

  return {
    labor_cairo_default: Number(data?.labor_cairo_default || 0),
    labor_outside_cairo_default: Number(data?.labor_outside_cairo_default || 0)
  };
}
