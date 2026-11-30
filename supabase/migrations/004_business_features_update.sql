-- ============================================================================
-- YMA Invoice Management System — Business Features Update (Migration 004)
-- ============================================================================
-- 1. Product Categories (public.product_categories + products.category_id)
-- 2. Labor Types & Configurable Default Prices (company_settings + invoices.labor_type)
-- 3. Per-Item Price Mode Selection for Admin (invoice_items.price_mode + RPC enforcement)
--
-- IMPORTANT: Run this script manually in Supabase SQL Editor.
-- Preserves all existing data, products, invoices, and RLS boundaries.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. PRODUCT CATEGORIES
-- ----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.product_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(name)) > 0),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_product_categories_name
  ON public.product_categories (pg_catalog.lower(pg_catalog.btrim(name)));

DROP TRIGGER IF EXISTS trg_product_categories_updated_at ON public.product_categories;
CREATE TRIGGER trg_product_categories_updated_at
  BEFORE UPDATE ON public.product_categories
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS category_id uuid REFERENCES public.product_categories(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_products_category_id ON public.products (category_id);

-- RLS & Privileges for product_categories (NO DELETE grant; ON DELETE RESTRICT also protects referenced rows)
ALTER TABLE public.product_categories ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.product_categories FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.product_categories TO authenticated;

DROP POLICY IF EXISTS product_categories_select ON public.product_categories;
CREATE POLICY product_categories_select ON public.product_categories
  FOR SELECT TO authenticated
  USING (is_active = true OR public.is_admin());

DROP POLICY IF EXISTS product_categories_admin_insert ON public.product_categories;
CREATE POLICY product_categories_admin_insert ON public.product_categories
  FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS product_categories_admin_update ON public.product_categories;
CREATE POLICY product_categories_admin_update ON public.product_categories
  FOR UPDATE TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- Update safe products_catalog view (still NEVER exposes cost_price, hides inactive category names)
CREATE OR REPLACE VIEW public.products_catalog
WITH (security_barrier = true) AS
SELECT
  p.id,
  p.name,
  p.selling_price,
  p.description,
  p.is_active,
  CASE WHEN c.is_active THEN p.category_id ELSE NULL END AS category_id,
  CASE WHEN c.is_active THEN c.name ELSE NULL END AS category_name,
  COALESCE(c.is_active, true) AS category_is_active
FROM public.products AS p
LEFT JOIN public.product_categories AS c ON c.id = p.category_id
WHERE p.is_active = true;

GRANT SELECT ON TABLE public.products_catalog TO authenticated;

-- ----------------------------------------------------------------------------
-- 2. LABOR TYPES & CONFIGURABLE DEFAULT PRICES
-- ----------------------------------------------------------------------------

ALTER TABLE public.company_settings
  ADD COLUMN IF NOT EXISTS labor_cairo_default numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (labor_cairo_default >= 0),
  ADD COLUMN IF NOT EXISTS labor_outside_cairo_default numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (labor_outside_cairo_default >= 0);

ALTER TABLE public.invoices
  ADD COLUMN IF NOT EXISTS labor_type text CHECK (labor_type IS NULL OR labor_type IN ('inside_cairo', 'outside_cairo'));

-- ----------------------------------------------------------------------------
-- 3. PER-ITEM PRICE SELECTION (ADMIN ONLY) + UPDATED RPCS
-- ----------------------------------------------------------------------------

ALTER TABLE public.invoice_items
  ADD COLUMN IF NOT EXISTS price_mode text NOT NULL DEFAULT 'selling' CHECK (price_mode IN ('selling', 'cost'));

-- 3A. Updated create_invoice_with_items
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
  v_labor_type text;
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
  v_price_mode text;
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

  v_labor_type := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'labor_type', '')), '');
  IF v_labor_type IS NOT NULL AND v_labor_type NOT IN ('inside_cairo', 'outside_cairo') THEN
    RAISE EXCEPTION 'Invalid labor type' USING ERRCODE = '22023';
  END IF;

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
    subtotal, labor_type, labor, tax_enabled, tax_rate, tax, pre_labor, grand_total,
    status, created_by, updated_by
  ) VALUES (
    v_invoice_number, v_invoice_date, v_customer_id, v_site_id,
    v_site_name, v_client_name, v_notes,
    v_approval_name, v_approval_font, v_show_stamp,
    0, v_labor_type, v_labor, v_tax_enabled, 14.00, 0, 0, v_labor,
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

    v_price_mode := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(v_item->>'price_mode', '')), ''), 'selling');
    IF v_price_mode NOT IN ('selling', 'cost') THEN
      RAISE EXCEPTION 'Invalid price mode on item %', v_idx USING ERRCODE = '22023';
    END IF;
    IF v_price_mode = 'cost' AND v_role <> 'admin' THEN
      RAISE EXCEPTION 'Only admin can select cost price mode' USING ERRCODE = '42501';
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
      v_item_cost := v_prod_cost;
      v_item_selling := CASE WHEN v_price_mode = 'cost' THEN v_prod_cost ELSE v_prod_selling END;
    ELSE
      -- Custom ad-hoc item: manual selling price allowed; cost_price_snapshot stays NULL
      v_price_mode := 'selling';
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
      product_name_snapshot, quantity, price_mode, cost_price_snapshot, selling_price_snapshot, line_total
    ) VALUES (
      v_invoice_id, v_product_id, v_idx,
      v_item_name, v_qty, v_price_mode, v_item_cost, v_item_selling, v_line_total
    );

    v_result_items := v_result_items || pg_catalog.jsonb_build_object(
      'sort_order', v_idx,
      'product_id', v_product_id,
      'product_name_snapshot', v_item_name,
      'quantity', v_qty,
      'price_mode', v_price_mode,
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
    'labor_type', i.labor_type,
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
          'price_mode', ii.price_mode,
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
    'labor_type', v_labor_type,
    'labor', v_labor,
    'grand_total', v_grand_total,
    'status', 'active',
    'items', v_result_items
  );
END;
$$;

-- 3B. Updated update_invoice_with_items (Admin only)
CREATE OR REPLACE FUNCTION public.update_invoice_with_items(
  p_invoice_id uuid,
  p_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_existing public.invoices%ROWTYPE;
  v_existing_item public.invoice_items%ROWTYPE;
  v_items jsonb;
  v_item jsonb;
  v_idx integer := 0;
  v_keep_ids uuid[] := ARRAY[]::uuid[];
  v_item_id uuid;
  v_product_id uuid;
  v_price_mode text;
  v_prod_name text;
  v_prod_selling numeric(12,2);
  v_prod_cost numeric(12,2);
  v_prod_active boolean;
  v_qty numeric(12,3);
  v_item_name text;
  v_item_selling numeric(12,2);
  v_item_cost numeric(12,2);
  v_line_total numeric(12,2);
  v_subtotal numeric(12,2) := 0;
  v_tax_enabled boolean;
  v_tax numeric(12,2) := 0;
  v_pre_labor numeric(12,2) := 0;
  v_labor_type text;
  v_labor numeric(12,2);
  v_grand_total numeric(12,2) := 0;
  v_invoice_number text;
  v_invoice_date date;
  v_site_name text;
  v_client_name text;
  v_notes text;
  v_approval_name text;
  v_approval_font text;
  v_show_stamp boolean;
  v_customer_id uuid;
  v_site_id uuid;
  v_old_audit jsonb;
  v_new_audit jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admin can update invoices' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_existing
  FROM public.invoices AS i
  WHERE i.id = p_invoice_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invoice % not found', p_invoice_id USING ERRCODE = 'P0002';
  END IF;

  IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'Invalid invoice payload' USING ERRCODE = '22023';
  END IF;

  v_items := p_payload->'items';
  IF v_items IS NULL OR pg_catalog.jsonb_typeof(v_items) <> 'array' OR pg_catalog.jsonb_array_length(v_items) = 0 THEN
    RAISE EXCEPTION 'Invoice must contain at least one item' USING ERRCODE = '22023';
  END IF;

  -- Snapshot old values for audit
  SELECT pg_catalog.jsonb_build_object(
    'invoice_number', v_existing.invoice_number,
    'invoice_date', v_existing.invoice_date,
    'site_name_snapshot', v_existing.site_name_snapshot,
    'client_name_snapshot', v_existing.client_name_snapshot,
    'subtotal', v_existing.subtotal,
    'tax_enabled', v_existing.tax_enabled,
    'tax', v_existing.tax,
    'pre_labor', v_existing.pre_labor,
    'labor_type', v_existing.labor_type,
    'labor', v_existing.labor,
    'grand_total', v_existing.grand_total,
    'status', v_existing.status,
    'items', COALESCE((
      SELECT pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
          'id', ii.id,
          'product_id', ii.product_id,
          'product_name_snapshot', ii.product_name_snapshot,
          'quantity', ii.quantity,
          'price_mode', ii.price_mode,
          'selling_price_snapshot', ii.selling_price_snapshot,
          'cost_price_snapshot', ii.cost_price_snapshot,
          'line_total', ii.line_total
        ) ORDER BY ii.sort_order
      )
      FROM public.invoice_items AS ii WHERE ii.invoice_id = p_invoice_id
    ), '[]'::jsonb)
  ) INTO v_old_audit;

  v_invoice_number := pg_catalog.btrim(COALESCE(NULLIF(p_payload->>'invoice_number', ''), v_existing.invoice_number));
  v_invoice_date := COALESCE((p_payload->>'invoice_date')::date, v_existing.invoice_date);
  v_site_name := pg_catalog.btrim(COALESCE(NULLIF(p_payload->>'site_name', ''), v_existing.site_name_snapshot));
  v_client_name := pg_catalog.btrim(COALESCE(p_payload->>'client_name', v_existing.client_name_snapshot));
  v_notes := COALESCE(p_payload->>'notes', v_existing.notes);
  v_approval_name := pg_catalog.btrim(COALESCE(p_payload->>'approval_name', v_existing.approval_name));
  v_approval_font := COALESCE(NULLIF(pg_catalog.btrim(p_payload->>'approval_font'), ''), v_existing.approval_font);
  IF v_approval_font NOT IN ('ruqaa', 'cursive', 'diwani', 'formal') THEN
    RAISE EXCEPTION 'Invalid approval font' USING ERRCODE = '22023';
  END IF;
  v_show_stamp := COALESCE((p_payload->>'show_stamp')::boolean, v_existing.show_stamp);
  v_tax_enabled := COALESCE((p_payload->>'tax_enabled')::boolean, v_existing.tax_enabled);

  v_labor_type := CASE WHEN p_payload ? 'labor_type'
    THEN NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'labor_type', '')), '')
    ELSE v_existing.labor_type END;
  IF v_labor_type IS NOT NULL AND v_labor_type NOT IN ('inside_cairo', 'outside_cairo') THEN
    RAISE EXCEPTION 'Invalid labor type' USING ERRCODE = '22023';
  END IF;

  v_labor := pg_catalog.round(COALESCE((p_payload->>'labor')::numeric, v_existing.labor), 2);
  IF v_labor < 0 THEN
    RAISE EXCEPTION 'Labor cannot be negative' USING ERRCODE = '22023';
  END IF;

  v_customer_id := CASE WHEN p_payload ? 'customer_id'
    THEN NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'customer_id', '')), '')::uuid
    ELSE v_existing.customer_id END;
  v_site_id := CASE WHEN p_payload ? 'site_id'
    THEN NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'site_id', '')), '')::uuid
    ELSE v_existing.site_id END;

  -- Upsert items preserving historical snapshots by invoice_item.id
  FOR v_item IN SELECT * FROM pg_catalog.jsonb_array_elements(v_items)
  LOOP
    v_idx := v_idx + 1;
    v_item_id := NULLIF(pg_catalog.btrim(COALESCE(v_item->>'id', '')), '')::uuid;
    v_qty := (v_item->>'quantity')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Item % quantity must be > 0', v_idx USING ERRCODE = '22023';
    END IF;

    IF v_item_id IS NOT NULL THEN
      SELECT * INTO v_existing_item
      FROM public.invoice_items AS ii
      WHERE ii.id = v_item_id AND ii.invoice_id = p_invoice_id;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'Invoice item % does not belong to invoice %', v_item_id, p_invoice_id USING ERRCODE = '22023';
      END IF;

      v_price_mode := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(v_item->>'price_mode', '')), ''), v_existing_item.price_mode, 'selling');
      IF v_price_mode NOT IN ('selling', 'cost') THEN
        RAISE EXCEPTION 'Invalid price mode on item %', v_idx USING ERRCODE = '22023';
      END IF;

      IF v_existing_item.product_id IS NOT NULL THEN
        -- Existing catalog item: NEVER accept client-submitted selling_price_snapshot or cost_price_snapshot
        v_item_name := v_existing_item.product_name_snapshot;
        IF v_price_mode <> v_existing_item.price_mode THEN
          -- Admin changed price_mode: resolve actual charged price from trusted DB values
          SELECT p.selling_price, p.cost_price INTO v_prod_selling, v_prod_cost
          FROM public.products AS p WHERE p.id = v_existing_item.product_id;
          IF FOUND THEN
            v_item_cost := COALESCE(v_existing_item.cost_price_snapshot, v_prod_cost);
            v_item_selling := CASE WHEN v_price_mode = 'cost' THEN v_prod_cost ELSE v_prod_selling END;
          ELSE
            v_item_cost := v_existing_item.cost_price_snapshot;
            v_item_selling := CASE WHEN v_price_mode = 'cost' AND v_item_cost IS NOT NULL THEN v_item_cost ELSE v_existing_item.selling_price_snapshot END;
          END IF;
        ELSE
          -- Unchanged price_mode: strictly preserve historical snapshots
          v_item_selling := v_existing_item.selling_price_snapshot;
          v_item_cost := v_existing_item.cost_price_snapshot;
        END IF;
      ELSE
        -- Existing custom item: always price_mode = 'selling' and cost_price_snapshot = NULL
        v_price_mode := 'selling';
        v_item_name := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(v_item->>'product_name_snapshot', '')), ''), v_existing_item.product_name_snapshot);
        v_item_selling := CASE
          WHEN v_item ? 'selling_price_snapshot' AND v_item->>'selling_price_snapshot' IS NOT NULL
          THEN pg_catalog.round((v_item->>'selling_price_snapshot')::numeric, 2)
          ELSE v_existing_item.selling_price_snapshot
        END;
        v_item_cost := NULL;
      END IF;

      IF v_item_selling < 0 OR (v_item_cost IS NOT NULL AND v_item_cost < 0) THEN
        RAISE EXCEPTION 'Item prices cannot be negative' USING ERRCODE = '22023';
      END IF;

      v_line_total := pg_catalog.round(v_qty * v_item_selling, 2);

      UPDATE public.invoice_items
      SET sort_order = v_idx,
          product_name_snapshot = v_item_name,
          quantity = v_qty,
          price_mode = v_price_mode,
          selling_price_snapshot = v_item_selling,
          cost_price_snapshot = v_item_cost,
          line_total = v_line_total
      WHERE id = v_item_id;

      v_keep_ids := pg_catalog.array_append(v_keep_ids, v_item_id);
    ELSE
      -- Newly added item during edit
      v_price_mode := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(v_item->>'price_mode', '')), ''), 'selling');
      IF v_price_mode NOT IN ('selling', 'cost') THEN
        RAISE EXCEPTION 'Invalid price mode on item %', v_idx USING ERRCODE = '22023';
      END IF;

      v_product_id := NULLIF(pg_catalog.btrim(COALESCE(v_item->>'product_id', '')), '')::uuid;
      IF v_product_id IS NOT NULL THEN
        SELECT p.name, p.selling_price, p.cost_price, p.is_active
        INTO v_prod_name, v_prod_selling, v_prod_cost, v_prod_active
        FROM public.products AS p WHERE p.id = v_product_id;

        IF NOT FOUND OR NOT v_prod_active THEN
          RAISE EXCEPTION 'Catalog product % unavailable or inactive', v_product_id USING ERRCODE = '23514';
        END IF;

        v_item_name := v_prod_name;
        v_item_cost := v_prod_cost;
        v_item_selling := CASE WHEN v_price_mode = 'cost' THEN v_prod_cost ELSE v_prod_selling END;
      ELSE
        -- Newly added custom item: always price_mode = 'selling' and cost_price_snapshot = NULL
        v_price_mode := 'selling';
        v_item_name := pg_catalog.btrim(COALESCE(v_item->>'product_name_snapshot', ''));
        IF v_item_name = '' THEN
          RAISE EXCEPTION 'Custom item name is required' USING ERRCODE = '22023';
        END IF;
        v_item_selling := pg_catalog.round((v_item->>'selling_price_snapshot')::numeric, 2);
        v_item_cost := NULL;
      END IF;

      IF v_item_selling IS NULL OR v_item_selling < 0 OR (v_item_cost IS NOT NULL AND v_item_cost < 0) THEN
        RAISE EXCEPTION 'Item prices cannot be negative' USING ERRCODE = '22023';
      END IF;

      v_line_total := pg_catalog.round(v_qty * v_item_selling, 2);

      INSERT INTO public.invoice_items (
        invoice_id, product_id, sort_order,
        product_name_snapshot, quantity, price_mode, cost_price_snapshot, selling_price_snapshot, line_total
      ) VALUES (
        p_invoice_id, v_product_id, v_idx,
        v_item_name, v_qty, v_price_mode, v_item_cost, v_item_selling, v_line_total
      )
      RETURNING id INTO v_item_id;

      v_keep_ids := pg_catalog.array_append(v_keep_ids, v_item_id);
    END IF;

    v_subtotal := pg_catalog.round(v_subtotal + v_line_total, 2);
  END LOOP;

  -- Remove deleted line items belonging to this invoice
  DELETE FROM public.invoice_items
  WHERE invoice_id = p_invoice_id
    AND NOT (id = ANY(v_keep_ids));

  v_tax := CASE WHEN v_tax_enabled THEN pg_catalog.round(v_subtotal * 0.14, 2) ELSE 0.00 END;
  v_pre_labor := pg_catalog.round(v_subtotal + v_tax, 2);
  v_grand_total := pg_catalog.round(v_pre_labor + v_labor, 2);

  UPDATE public.invoices
  SET invoice_number = v_invoice_number,
      invoice_date = v_invoice_date,
      customer_id = v_customer_id,
      site_id = v_site_id,
      site_name_snapshot = v_site_name,
      client_name_snapshot = v_client_name,
      notes = v_notes,
      approval_name = v_approval_name,
      approval_font = v_approval_font,
      show_stamp = v_show_stamp,
      subtotal = v_subtotal,
      labor_type = v_labor_type,
      labor = v_labor,
      tax_enabled = v_tax_enabled,
      tax = v_tax,
      pre_labor = v_pre_labor,
      grand_total = v_grand_total,
      updated_by = v_actor_id
  WHERE id = p_invoice_id;

  SELECT pg_catalog.jsonb_build_object(
    'invoice_number', i.invoice_number,
    'invoice_date', i.invoice_date,
    'site_name_snapshot', i.site_name_snapshot,
    'client_name_snapshot', i.client_name_snapshot,
    'subtotal', i.subtotal,
    'tax_enabled', i.tax_enabled,
    'tax', i.tax,
    'pre_labor', i.pre_labor,
    'labor_type', i.labor_type,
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
          'price_mode', ii.price_mode,
          'selling_price_snapshot', ii.selling_price_snapshot,
          'cost_price_snapshot', ii.cost_price_snapshot,
          'line_total', ii.line_total
        ) ORDER BY ii.sort_order
      )
      FROM public.invoice_items AS ii WHERE ii.invoice_id = i.id
    )
  ) INTO v_new_audit
  FROM public.invoices AS i WHERE i.id = p_invoice_id;

  INSERT INTO public.invoice_audit_log (invoice_id, actor_id, action, old_values, new_values)
  VALUES (p_invoice_id, v_actor_id, 'update', v_old_audit, v_new_audit);

  RETURN v_new_audit || pg_catalog.jsonb_build_object('id', p_invoice_id);
END;
$$;

-- ----------------------------------------------------------------------------
-- 4. RPC EXECUTION PRIVILEGES
-- ----------------------------------------------------------------------------

REVOKE ALL ON FUNCTION
  public.create_invoice_with_items(jsonb),
  public.update_invoice_with_items(uuid, jsonb)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  public.create_invoice_with_items(jsonb),
  public.update_invoice_with_items(uuid, jsonb)
TO authenticated;
