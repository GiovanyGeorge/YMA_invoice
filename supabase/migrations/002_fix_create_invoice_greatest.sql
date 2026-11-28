-- ============================================================================
-- Migration: 002_fix_create_invoice_greatest.sql
-- Purpose: Replace pg_catalog.greatest(...) with SQL GREATEST(...) inside
--          public.create_invoice_with_items(jsonb), because GREATEST is a
--          PostgreSQL SQL keyword expression rather than a pg_catalog function.
-- Safe to run on existing database (idempotent CREATE OR REPLACE FUNCTION).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.create_invoice_with_items(p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_role text := public.current_user_role();
  v_invoice_id uuid;
  v_invoice_number text;
  v_invoice_date date;
  v_customer_id uuid;
  v_site_id uuid;
  v_site_name text;
  v_client_name text;
  v_notes text;
  v_approval_name text;
  v_approval_font text;
  v_show_stamp boolean;
  v_labor numeric(12,2);
  v_tax_enabled boolean;
  v_subtotal numeric(12,2) := 0;
  v_tax numeric(12,2) := 0;
  v_pre_labor numeric(12,2) := 0;
  v_grand_total numeric(12,2) := 0;
  v_year integer;
  v_seq integer;
  v_prefix text;
  v_match text[];
  v_items jsonb;
  v_item jsonb;
  v_idx integer := 0;
  v_product_id uuid;
  v_prod_name text;
  v_prod_selling numeric(12,2);
  v_prod_cost numeric(12,2);
  v_prod_active boolean;
  v_qty numeric(12,3);
  v_item_name text;
  v_item_selling numeric(12,2);
  v_item_cost numeric(12,2);
  v_line_total numeric(12,2);
  v_result_items jsonb := '[]'::jsonb;
  v_audit_new jsonb;
BEGIN
  IF v_actor_id IS NULL OR v_role NOT IN ('company', 'admin') THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'Invalid invoice payload' USING ERRCODE = '22023';
  END IF;

  v_items := p_payload->'items';
  IF v_items IS NULL OR pg_catalog.jsonb_typeof(v_items) <> 'array' OR pg_catalog.jsonb_array_length(v_items) = 0 THEN
    RAISE EXCEPTION 'Invoice must contain at least one item' USING ERRCODE = '22023';
  END IF;

  v_invoice_date := COALESCE((p_payload->>'invoice_date')::date, CURRENT_DATE);
  v_site_name := pg_catalog.btrim(COALESCE(p_payload->>'site_name', ''));
  IF v_site_name = '' THEN
    RAISE EXCEPTION 'Site name is required' USING ERRCODE = '22023';
  END IF;

  v_client_name := pg_catalog.btrim(COALESCE(p_payload->>'client_name', ''));
  v_notes := COALESCE(p_payload->>'notes', '');
  v_approval_name := pg_catalog.btrim(COALESCE(p_payload->>'approval_name', ''));
  v_approval_font := COALESCE(NULLIF(pg_catalog.btrim(p_payload->>'approval_font'), ''), 'ruqaa');
  IF v_approval_font NOT IN ('ruqaa', 'cursive', 'diwani', 'formal') THEN
    RAISE EXCEPTION 'Invalid approval font' USING ERRCODE = '22023';
  END IF;

  v_show_stamp := COALESCE((p_payload->>'show_stamp')::boolean, true);
  v_tax_enabled := COALESCE((p_payload->>'tax_enabled')::boolean, false);
  v_labor := pg_catalog.round(COALESCE((p_payload->>'labor')::numeric, 0), 2);
  IF v_labor < 0 THEN
    RAISE EXCEPTION 'Labor cannot be negative' USING ERRCODE = '22023';
  END IF;

  v_customer_id := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'customer_id', '')), '')::uuid;
  v_site_id := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'site_id', '')), '')::uuid;

  -- Resolve invoice number atomically
  SELECT cs.invoice_prefix INTO v_prefix
  FROM public.company_settings AS cs WHERE cs.id = 1;
  v_prefix := COALESCE(NULLIF(pg_catalog.btrim(v_prefix), ''), 'YMA');

  v_invoice_number := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'invoice_number', '')), '');
  IF v_invoice_number IS NULL THEN
    v_year := pg_catalog.date_part('year', v_invoice_date)::integer;
    INSERT INTO public.invoice_sequences (year, last_seq)
    VALUES (v_year, 1)
    ON CONFLICT (year) DO UPDATE
      SET last_seq = public.invoice_sequences.last_seq + 1
    RETURNING last_seq INTO v_seq;

    v_invoice_number := pg_catalog.format('%s-%s-%s', v_prefix, v_year, pg_catalog.lpad(v_seq::text, 4, '0'));
  ELSE
    -- If manual number follows PREFIX-YYYY-NNNN, keep sequence >= manual NNNN
    v_match := pg_catalog.regexp_match(v_invoice_number, '^' || v_prefix || '-(\d{4})-(\d+)$');
    IF v_match IS NOT NULL THEN
      v_year := v_match[1]::integer;
      v_seq := v_match[2]::integer;
      INSERT INTO public.invoice_sequences (year, last_seq)
      VALUES (v_year, v_seq)
      ON CONFLICT (year) DO UPDATE
        SET last_seq = GREATEST(public.invoice_sequences.last_seq, EXCLUDED.last_seq);
    END IF;
  END IF;

  -- Insert temporary header with 0 totals; updated after verified item insertion
  INSERT INTO public.invoices (
    invoice_number, invoice_date, customer_id, site_id,
    site_name_snapshot, client_name_snapshot, notes,
    approval_name, approval_font, show_stamp,
    subtotal, labor, tax_enabled, tax_rate, tax, pre_labor, grand_total,
    status, created_by, updated_by
  ) VALUES (
    v_invoice_number, v_invoice_date, v_customer_id, v_site_id,
    v_site_name, v_client_name, v_notes,
    v_approval_name, v_approval_font, v_show_stamp,
    0, v_labor, v_tax_enabled, 14.00, 0, 0, v_labor,
    'active', v_actor_id, v_actor_id
  )
  RETURNING id INTO v_invoice_id;

  -- Process and insert items
  FOR v_item IN SELECT * FROM pg_catalog.jsonb_array_elements(v_items)
  LOOP
    v_idx := v_idx + 1;
    v_qty := (v_item->>'quantity')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Item % quantity must be greater than zero', v_idx USING ERRCODE = '22023';
    END IF;

    v_product_id := NULLIF(pg_catalog.btrim(COALESCE(v_item->>'product_id', '')), '')::uuid;

    IF v_product_id IS NOT NULL THEN
      -- Catalog item: ALWAYS fetch selling_price and cost_price from DB; reject inactive
      SELECT p.name, p.selling_price, p.cost_price, p.is_active
      INTO v_prod_name, v_prod_selling, v_prod_cost, v_prod_active
      FROM public.products AS p
      WHERE p.id = v_product_id;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'Catalog product % not found', v_product_id USING ERRCODE = '23503';
      END IF;
      IF NOT v_prod_active THEN
        RAISE EXCEPTION 'Catalog product "%" is inactive and cannot be added', v_prod_name USING ERRCODE = '23514';
      END IF;

      v_item_name := v_prod_name;
      v_item_selling := v_prod_selling;
      v_item_cost := v_prod_cost;
    ELSE
      -- Custom ad-hoc item: manual selling price allowed; cost_price_snapshot stays NULL
      v_item_name := pg_catalog.btrim(COALESCE(v_item->>'product_name_snapshot', ''));
      IF v_item_name = '' THEN
        RAISE EXCEPTION 'Custom item % name is required', v_idx USING ERRCODE = '22023';
      END IF;
      v_item_selling := pg_catalog.round((v_item->>'selling_price_snapshot')::numeric, 2);
      IF v_item_selling IS NULL OR v_item_selling < 0 THEN
        RAISE EXCEPTION 'Custom item % selling price must be >= 0', v_idx USING ERRCODE = '22023';
      END IF;
      v_item_cost := NULL;
    END IF;

    v_line_total := pg_catalog.round(v_qty * v_item_selling, 2);
    v_subtotal := pg_catalog.round(v_subtotal + v_line_total, 2);

    INSERT INTO public.invoice_items (
      invoice_id, product_id, sort_order,
      product_name_snapshot, quantity, cost_price_snapshot, selling_price_snapshot, line_total
    ) VALUES (
      v_invoice_id, v_product_id, v_idx,
      v_item_name, v_qty, v_item_cost, v_item_selling, v_line_total
    );

    v_result_items := v_result_items || pg_catalog.jsonb_build_object(
      'sort_order', v_idx,
      'product_id', v_product_id,
      'product_name_snapshot', v_item_name,
      'quantity', v_qty,
      'selling_price_snapshot', v_item_selling,
      'line_total', v_line_total
    );
  END LOOP;

  -- Exact YMA VAT & Labor calculation order
  v_tax := CASE WHEN v_tax_enabled THEN pg_catalog.round(v_subtotal * 0.14, 2) ELSE 0.00 END;
  v_pre_labor := pg_catalog.round(v_subtotal + v_tax, 2);
  v_grand_total := pg_catalog.round(v_pre_labor + v_labor, 2);

  UPDATE public.invoices
  SET subtotal = v_subtotal,
      tax = v_tax,
      pre_labor = v_pre_labor,
      grand_total = v_grand_total
  WHERE id = v_invoice_id;

  -- Audit log entry (includes full server-verified snapshot)
  SELECT pg_catalog.jsonb_build_object(
    'invoice_number', i.invoice_number,
    'invoice_date', i.invoice_date,
    'site_name_snapshot', i.site_name_snapshot,
    'client_name_snapshot', i.client_name_snapshot,
    'subtotal', i.subtotal,
    'tax_enabled', i.tax_enabled,
    'tax', i.tax,
    'pre_labor', i.pre_labor,
    'labor', i.labor,
    'grand_total', i.grand_total,
    'status', i.status,
    'items', (
      SELECT pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
          'id', ii.id,
          'product_id', ii.product_id,
          'product_name_snapshot', ii.product_name_snapshot,
          'quantity', ii.quantity,
          'selling_price_snapshot', ii.selling_price_snapshot,
          'cost_price_snapshot', ii.cost_price_snapshot,
          'line_total', ii.line_total
        ) ORDER BY ii.sort_order
      )
      FROM public.invoice_items AS ii WHERE ii.invoice_id = i.id
    )
  ) INTO v_audit_new
  FROM public.invoices AS i WHERE i.id = v_invoice_id;

  INSERT INTO public.invoice_audit_log (invoice_id, actor_id, action, old_values, new_values)
  VALUES (v_invoice_id, v_actor_id, 'create', NULL, v_audit_new);

  -- Return response (never expose cost_price_snapshot to company role)
  RETURN pg_catalog.jsonb_build_object(
    'id', v_invoice_id,
    'invoice_number', v_invoice_number,
    'invoice_date', v_invoice_date,
    'site_name_snapshot', v_site_name,
    'client_name_snapshot', v_client_name,
    'notes', v_notes,
    'approval_name', v_approval_name,
    'approval_font', v_approval_font,
    'show_stamp', v_show_stamp,
    'subtotal', v_subtotal,
    'tax_enabled', v_tax_enabled,
    'tax_rate', 14.00,
    'tax', v_tax,
    'pre_labor', v_pre_labor,
    'labor', v_labor,
    'grand_total', v_grand_total,
    'status', 'active',
    'items', v_result_items
  );
END;
$$;
