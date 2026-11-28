-- YMA — Admin-only RPC to permanently clear all business data
-- Preserves profiles and auth.users so Admin remains authenticated.
-- Run this script in Supabase SQL Editor.

CREATE OR REPLACE FUNCTION public.admin_clear_all_data()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin privileges required';
  END IF;

  -- Delete in foreign-key-safe order (ON DELETE RESTRICT on invoice_items & audit_log)
  DELETE FROM public.invoice_audit_log;
  DELETE FROM public.invoice_items;
  DELETE FROM public.invoices;
  DELETE FROM public.invoice_counters;
  DELETE FROM public.sites;
  DELETE FROM public.customers;
  DELETE FROM public.products;

  RETURN jsonb_build_object('success', true);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_clear_all_data() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_clear_all_data() TO authenticated;
