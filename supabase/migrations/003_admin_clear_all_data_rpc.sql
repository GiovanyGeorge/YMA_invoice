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
  -- WHERE true satisfies Supabase pg-safeupdate requirement
  DELETE FROM public.invoice_audit_log WHERE true;
  DELETE FROM public.invoice_items WHERE true;
  DELETE FROM public.invoices WHERE true;
  DELETE FROM public.invoice_sequences WHERE true;
  DELETE FROM public.sites WHERE true;
  DELETE FROM public.customers WHERE true;
  DELETE FROM public.products WHERE true;

  RETURN jsonb_build_object('success', true);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_clear_all_data() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_clear_all_data() TO authenticated;
