-- ============================================================================
-- YMA Automation Engineering — Initial Clean Supabase Schema & Security
-- Migration: supabase/migrations/001_initial_schema.sql
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- 1. TABLES (Dependency Order)
-- ----------------------------------------------------------------------------

-- 1.1 Profiles (1:1 with auth.users, role locked against client escalation)
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL,
  role text NOT NULL DEFAULT 'company' CHECK (role IN ('company', 'admin')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

-- 1.2 Products (Admin-only direct access; cost_price required)
CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(name)) > 0),
  cost_price numeric(12,2) NOT NULL CHECK (cost_price >= 0),
  selling_price numeric(12,2) NOT NULL CHECK (selling_price >= 0),
  description text NOT NULL DEFAULT '',
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

-- 1.3 Customers (no global UNIQUE on name; identified by uuid)
CREATE TABLE public.customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(name)) > 0),
  phone text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

-- 1.4 Sites (no global UNIQUE on name; optionally linked to customers)
CREATE TABLE public.sites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id uuid REFERENCES public.customers(id) ON DELETE SET NULL,
  name text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(name)) > 0),
  phone text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

-- 1.5 Invoices (preserves calculation model, snapshots, and soft cancellation)
CREATE TABLE public.invoices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_number text NOT NULL UNIQUE CHECK (pg_catalog.length(pg_catalog.btrim(invoice_number)) > 0),
  invoice_date date NOT NULL,
  customer_id uuid REFERENCES public.customers(id) ON DELETE SET NULL,
  site_id uuid REFERENCES public.sites(id) ON DELETE SET NULL,
  site_name_snapshot text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(site_name_snapshot)) > 0),
  client_name_snapshot text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  approval_name text NOT NULL DEFAULT '',
  approval_font text NOT NULL DEFAULT 'ruqaa' CHECK (approval_font IN ('ruqaa', 'cursive', 'diwani', 'formal')),
  show_stamp boolean NOT NULL DEFAULT true,
  subtotal numeric(12,2) NOT NULL CHECK (subtotal >= 0),
  labor numeric(12,2) NOT NULL DEFAULT 0 CHECK (labor >= 0),
  tax_enabled boolean NOT NULL DEFAULT false,
  tax_rate numeric(5,2) NOT NULL DEFAULT 14.00 CHECK (tax_rate = 14.00),
  tax numeric(12,2) NOT NULL DEFAULT 0 CHECK (tax >= 0),
  pre_labor numeric(12,2) NOT NULL CHECK (pre_labor >= 0),
  grand_total numeric(12,2) NOT NULL CHECK (grand_total >= 0),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
  cancelled_at timestamptz,
  cancelled_by uuid REFERENCES public.profiles(id),
  created_by uuid NOT NULL REFERENCES public.profiles(id),
  updated_by uuid REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_invoices_tax_calc CHECK (
    (tax_enabled = false AND tax = 0)
    OR (tax_enabled = true AND tax = pg_catalog.round(subtotal * 0.14, 2))
  ),
  CONSTRAINT chk_invoices_pre_labor CHECK (pre_labor = pg_catalog.round(subtotal + tax, 2)),
  CONSTRAINT chk_invoices_grand_total CHECK (grand_total = pg_catalog.round(pre_labor + labor, 2))
);

-- 1.6 Invoice Items (immutable historical snapshots; ON DELETE RESTRICT on invoice & product)
CREATE TABLE public.invoice_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id uuid NOT NULL REFERENCES public.invoices(id) ON DELETE RESTRICT,
  product_id uuid REFERENCES public.products(id) ON DELETE RESTRICT,
  sort_order integer NOT NULL DEFAULT 1,
  product_name_snapshot text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(product_name_snapshot)) > 0),
  quantity numeric(12,3) NOT NULL CHECK (quantity > 0),
  cost_price_snapshot numeric(12,2) CHECK (cost_price_snapshot >= 0),
  selling_price_snapshot numeric(12,2) NOT NULL CHECK (selling_price_snapshot >= 0),
  line_total numeric(12,2) NOT NULL CHECK (line_total = pg_catalog.round(quantity * selling_price_snapshot, 2))
);

-- 1.7 Invoice Audit Log (append-only via trusted SECURITY DEFINER RPCs)
CREATE TABLE public.invoice_audit_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id uuid NOT NULL REFERENCES public.invoices(id) ON DELETE RESTRICT,
  actor_id uuid NOT NULL REFERENCES public.profiles(id),
  action text NOT NULL CHECK (action IN ('create', 'update', 'cancel', 'restore')),
  old_values jsonb,
  new_values jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

-- 1.8 Company Settings (singleton row id = 1)
CREATE TABLE public.company_settings (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  company_name text NOT NULL DEFAULT 'YMA Automation Engineering',
  default_vat_rate numeric(5,2) NOT NULL DEFAULT 14.00 CHECK (default_vat_rate = 14.00),
  invoice_prefix text NOT NULL DEFAULT 'YMA',
  default_show_stamp boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

INSERT INTO public.company_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;

-- 1.9 Invoice Sequences (atomic per-year counter for YMA-YYYY-NNNN)
CREATE TABLE public.invoice_sequences (
  year integer PRIMARY KEY CHECK (year >= 2000 AND year <= 2100),
  last_seq integer NOT NULL DEFAULT 0 CHECK (last_seq >= 0)
);

-- ----------------------------------------------------------------------------
-- 2. INDEXES
-- ----------------------------------------------------------------------------

CREATE INDEX idx_products_active_name ON public.products (is_active, name);
CREATE INDEX idx_sites_customer_id ON public.sites (customer_id);
CREATE INDEX idx_invoices_date ON public.invoices (invoice_date DESC);
CREATE INDEX idx_invoices_status ON public.invoices (status);
CREATE INDEX idx_invoices_customer_id ON public.invoices (customer_id);
CREATE INDEX idx_invoices_site_id ON public.invoices (site_id);
CREATE INDEX idx_invoices_created_at ON public.invoices (created_at DESC);
CREATE INDEX idx_invoice_items_invoice_sort ON public.invoice_items (invoice_id, sort_order);
CREATE INDEX idx_invoice_items_product_id ON public.invoice_items (product_id);
CREATE INDEX idx_invoice_audit_log_invoice_id ON public.invoice_audit_log (invoice_id, created_at DESC);

-- ----------------------------------------------------------------------------
-- 3. SAFE PRODUCT CATALOG VIEW (No cost_price exposed)
-- ----------------------------------------------------------------------------
-- Owned by postgres with security_barrier = true and default security_invoker = false
-- so authenticated Company users can read active selling prices without having
-- direct SELECT privileges on public.products.

CREATE OR REPLACE VIEW public.products_catalog
WITH (security_barrier = true) AS
SELECT
  p.id,
  p.name,
  p.selling_price,
  p.description,
  p.is_active
FROM public.products AS p
WHERE p.is_active = true;

-- ----------------------------------------------------------------------------
-- 4. TRIGGERS & INTEGRITY FUNCTIONS
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_products_updated_at
  BEFORE UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_customers_updated_at
  BEFORE UPDATE ON public.customers
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_sites_updated_at
  BEFORE UPDATE ON public.sites
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_invoices_updated_at
  BEFORE UPDATE ON public.invoices
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_company_settings_updated_at
  BEFORE UPDATE ON public.company_settings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Prevent any authenticated client from escalating or changing profile.role
CREATE OR REPLACE FUNCTION public.prevent_role_self_escalation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role THEN
    IF auth.uid() IS NOT NULL AND CURRENT_USER NOT IN ('postgres', 'supabase_admin', 'service_role') THEN
      RAISE EXCEPTION 'Unauthorized attempt to modify profile role'
        USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_profiles_protect_role
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.prevent_role_self_escalation();

-- Deferred trigger ensuring invoice_items line_total sum always matches invoices.subtotal
CREATE OR REPLACE FUNCTION public.verify_invoice_subtotal_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_invoice_id uuid;
  v_inv_subtotal numeric(12,2);
  v_items_subtotal numeric(12,2);
  v_item_count integer;
BEGIN
  IF TG_TABLE_NAME = 'invoices' THEN
    v_invoice_id := NEW.id;
  ELSE
    v_invoice_id := COALESCE(NEW.invoice_id, OLD.invoice_id);
  END IF;

  SELECT i.subtotal
  INTO v_inv_subtotal
  FROM public.invoices AS i
  WHERE i.id = v_invoice_id;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT
    pg_catalog.count(*)::integer,
    COALESCE(pg_catalog.round(pg_catalog.sum(ii.line_total), 2), 0.00)
  INTO v_item_count, v_items_subtotal
  FROM public.invoice_items AS ii
  WHERE ii.invoice_id = v_invoice_id;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'Invoice % must contain at least one item', v_invoice_id
      USING ERRCODE = '23514';
  END IF;

  IF v_inv_subtotal IS DISTINCT FROM v_items_subtotal THEN
    RAISE EXCEPTION 'Invoice % subtotal (%) does not match sum of items (%)',
      v_invoice_id, v_inv_subtotal, v_items_subtotal
      USING ERRCODE = '23514';
  END IF;

  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER trg_invoices_subtotal_check
  AFTER INSERT OR UPDATE ON public.invoices
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_invoice_subtotal_integrity();

CREATE CONSTRAINT TRIGGER trg_invoice_items_subtotal_check
  AFTER INSERT OR UPDATE OR DELETE ON public.invoice_items
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_invoice_subtotal_integrity();

-- ----------------------------------------------------------------------------
-- 5. ROLE HELPER FUNCTIONS (Non-recursive SECURITY DEFINER)
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p.role
  FROM public.profiles AS p
  WHERE p.id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(public.current_user_role() = 'admin', false);
$$;

CREATE OR REPLACE FUNCTION public.is_authenticated_staff()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(public.current_user_role() IN ('company', 'admin'), false);
$$;

-- ----------------------------------------------------------------------------
-- 6. ROW LEVEL SECURITY (RLS) & PRIVILEGES
-- ----------------------------------------------------------------------------

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sites ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoice_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoice_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.company_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoice_sequences ENABLE ROW LEVEL SECURITY;

-- Revoke default PUBLIC and anon access on all tables and views
REVOKE ALL ON TABLE
  public.profiles,
  public.products,
  public.products_catalog,
  public.customers,
  public.sites,
  public.invoices,
  public.invoice_items,
  public.invoice_audit_log,
  public.company_settings,
  public.invoice_sequences
FROM PUBLIC, anon;

REVOKE ALL ON TABLE
  public.profiles,
  public.products,
  public.products_catalog,
  public.customers,
  public.sites,
  public.invoices,
  public.invoice_items,
  public.invoice_audit_log,
  public.company_settings,
  public.invoice_sequences
FROM authenticated;

-- Grant minimal table/view privileges to authenticated (enforced by RLS)
GRANT SELECT, UPDATE (full_name) ON TABLE public.profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.products TO authenticated;
GRANT SELECT ON TABLE public.products_catalog TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.customers TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.sites TO authenticated;
GRANT SELECT ON TABLE public.invoices TO authenticated;
GRANT SELECT ON TABLE public.invoice_items TO authenticated;
GRANT SELECT ON TABLE public.invoice_audit_log TO authenticated;
GRANT SELECT, UPDATE ON TABLE public.company_settings TO authenticated;

-- Profiles RLS
CREATE POLICY profiles_select_own_or_admin ON public.profiles
  FOR SELECT TO authenticated
  USING (id = auth.uid() OR public.is_admin());

CREATE POLICY profiles_update_own_name ON public.profiles
  FOR UPDATE TO authenticated
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- Products RLS (Admin only — Company uses products_catalog view; NO DELETE, use is_active = false)
CREATE POLICY products_admin_select ON public.products
  FOR SELECT TO authenticated
  USING (public.is_admin());

CREATE POLICY products_admin_insert ON public.products
  FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY products_admin_update ON public.products
  FOR UPDATE TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- Customers RLS (Company & Admin)
CREATE POLICY customers_staff_all ON public.customers
  FOR ALL TO authenticated
  USING (public.is_authenticated_staff())
  WITH CHECK (public.is_authenticated_staff());

-- Sites RLS (Company & Admin)
CREATE POLICY sites_staff_all ON public.sites
  FOR ALL TO authenticated
  USING (public.is_authenticated_staff())
  WITH CHECK (public.is_authenticated_staff());

-- Invoices RLS (Admin SELECT only; mutations via trusted RPCs; NO DELETE)
CREATE POLICY invoices_admin_select ON public.invoices
  FOR SELECT TO authenticated
  USING (public.is_admin());

-- Invoice Items RLS (Admin SELECT only; mutations via trusted RPCs; NO DELETE)
CREATE POLICY invoice_items_admin_select ON public.invoice_items
  FOR SELECT TO authenticated
  USING (public.is_admin());

-- Invoice Audit Log RLS (Admin SELECT only; append-only via trusted RPCs)
CREATE POLICY audit_log_admin_select ON public.invoice_audit_log
  FOR SELECT TO authenticated
  USING (public.is_admin());

-- Company Settings RLS
CREATE POLICY company_settings_staff_select ON public.company_settings
  FOR SELECT TO authenticated
  USING (public.is_authenticated_staff());

CREATE POLICY company_settings_admin_update ON public.company_settings
  FOR UPDATE TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- ----------------------------------------------------------------------------
-- 7. TRUSTED BUSINESS RPC FUNCTIONS (SECURITY DEFINER)
-- ----------------------------------------------------------------------------

-- 7.1 Peek next invoice number (display preview only; does not consume sequence)
CREATE OR REPLACE FUNCTION public.peek_next_invoice_number(
  p_year integer DEFAULT pg_catalog.date_part('year', CURRENT_DATE)::integer
)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_year integer;
  v_last_seq integer;
  v_prefix text;
BEGIN
  IF NOT public.is_authenticated_staff() THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  v_year := COALESCE(p_year, pg_catalog.date_part('year', CURRENT_DATE)::integer);
  IF v_year < 2000 OR v_year > 2100 THEN
    RAISE EXCEPTION 'Invalid invoice year: %', v_year USING ERRCODE = '22023';
  END IF;

  SELECT cs.invoice_prefix INTO v_prefix
  FROM public.company_settings AS cs
  WHERE cs.id = 1;
  v_prefix := COALESCE(NULLIF(pg_catalog.btrim(v_prefix), ''), 'YMA');

  SELECT s.last_seq INTO v_last_seq
  FROM public.invoice_sequences AS s
  WHERE s.year = v_year;

  RETURN pg_catalog.format('%s-%s-%s', v_prefix, v_year, pg_catalog.lpad((COALESCE(v_last_seq, 0) + 1)::text, 4, '0'));
END;
$$;

-- 7.2 Create invoice + items atomically (enforces catalog prices & VAT rules)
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
        SET last_seq = pg_catalog.greatest(public.invoice_sequences.last_seq, EXCLUDED.last_seq);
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

-- 7.3 Update invoice + items (Admin only; preserves historical snapshots by invoice_item.id)
CREATE OR REPLACE FUNCTION public.update_invoice_with_items(p_invoice_id uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_existing public.invoices%ROWTYPE;
  v_old_audit jsonb;
  v_new_audit jsonb;
  v_items jsonb;
  v_item jsonb;
  v_idx integer := 0;
  v_keep_ids uuid[] := ARRAY[]::uuid[];
  v_item_id uuid;
  v_existing_item public.invoice_items%ROWTYPE;
  v_product_id uuid;
  v_prod_name text;
  v_prod_selling numeric(12,2);
  v_prod_cost numeric(12,2);
  v_prod_active boolean;
  v_item_name text;
  v_qty numeric(12,3);
  v_item_selling numeric(12,2);
  v_item_cost numeric(12,2);
  v_line_total numeric(12,2);
  v_subtotal numeric(12,2) := 0;
  v_labor numeric(12,2);
  v_tax_enabled boolean;
  v_tax numeric(12,2);
  v_pre_labor numeric(12,2);
  v_grand_total numeric(12,2);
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
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin privileges required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_existing
  FROM public.invoices AS i
  WHERE i.id = p_invoice_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invoice not found' USING ERRCODE = 'P0002';
  END IF;

  v_items := p_payload->'items';
  IF v_items IS NULL OR pg_catalog.jsonb_typeof(v_items) <> 'array' OR pg_catalog.jsonb_array_length(v_items) = 0 THEN
    RAISE EXCEPTION 'Invoice must contain at least one item' USING ERRCODE = '22023';
  END IF;

  -- Capture full pre-edit snapshot for audit log
  SELECT pg_catalog.jsonb_build_object(
    'invoice_number', v_existing.invoice_number,
    'invoice_date', v_existing.invoice_date,
    'site_name_snapshot', v_existing.site_name_snapshot,
    'client_name_snapshot', v_existing.client_name_snapshot,
    'subtotal', v_existing.subtotal,
    'tax_enabled', v_existing.tax_enabled,
    'tax', v_existing.tax,
    'pre_labor', v_existing.pre_labor,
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

      -- Retain historical snapshots unless explicitly overridden by Admin
      v_item_name := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(v_item->>'product_name_snapshot', '')), ''), v_existing_item.product_name_snapshot);
      v_item_selling := CASE
        WHEN v_item ? 'selling_price_snapshot' AND v_item->>'selling_price_snapshot' IS NOT NULL
        THEN pg_catalog.round((v_item->>'selling_price_snapshot')::numeric, 2)
        ELSE v_existing_item.selling_price_snapshot
      END;
      v_item_cost := CASE
        WHEN v_item ? 'cost_price_snapshot' AND NULLIF(pg_catalog.btrim(COALESCE(v_item->>'cost_price_snapshot', '')), '') IS NOT NULL
        THEN pg_catalog.round((v_item->>'cost_price_snapshot')::numeric, 2)
        ELSE v_existing_item.cost_price_snapshot
      END;

      IF v_item_selling < 0 OR (v_item_cost IS NOT NULL AND v_item_cost < 0) THEN
        RAISE EXCEPTION 'Item prices cannot be negative' USING ERRCODE = '22023';
      END IF;

      v_line_total := pg_catalog.round(v_qty * v_item_selling, 2);

      UPDATE public.invoice_items
      SET sort_order = v_idx,
          product_name_snapshot = v_item_name,
          quantity = v_qty,
          selling_price_snapshot = v_item_selling,
          cost_price_snapshot = v_item_cost,
          line_total = v_line_total
      WHERE id = v_item_id;

      v_keep_ids := pg_catalog.array_append(v_keep_ids, v_item_id);
    ELSE
      -- Newly added item during edit
      v_product_id := NULLIF(pg_catalog.btrim(COALESCE(v_item->>'product_id', '')), '')::uuid;
      IF v_product_id IS NOT NULL THEN
        SELECT p.name, p.selling_price, p.cost_price, p.is_active
        INTO v_prod_name, v_prod_selling, v_prod_cost, v_prod_active
        FROM public.products AS p WHERE p.id = v_product_id;

        IF NOT FOUND OR NOT v_prod_active THEN
          RAISE EXCEPTION 'Catalog product % unavailable or inactive', v_product_id USING ERRCODE = '23514';
        END IF;

        -- Newly added catalog items ALWAYS fetch name, selling_price, and cost_price from public.products
        v_item_name := v_prod_name;
        v_item_selling := v_prod_selling;
        v_item_cost := v_prod_cost;
      ELSE
        v_item_name := pg_catalog.btrim(COALESCE(v_item->>'product_name_snapshot', ''));
        IF v_item_name = '' THEN
          RAISE EXCEPTION 'Custom item name is required' USING ERRCODE = '22023';
        END IF;
        v_item_selling := pg_catalog.round((v_item->>'selling_price_snapshot')::numeric, 2);
        v_item_cost := CASE
          WHEN v_item ? 'cost_price_snapshot' AND NULLIF(pg_catalog.btrim(COALESCE(v_item->>'cost_price_snapshot', '')), '') IS NOT NULL
          THEN pg_catalog.round((v_item->>'cost_price_snapshot')::numeric, 2)
          ELSE NULL
        END;
      END IF;

      IF v_item_selling IS NULL OR v_item_selling < 0 OR (v_item_cost IS NOT NULL AND v_item_cost < 0) THEN
        RAISE EXCEPTION 'Item prices cannot be negative' USING ERRCODE = '22023';
      END IF;

      v_line_total := pg_catalog.round(v_qty * v_item_selling, 2);

      INSERT INTO public.invoice_items (
        invoice_id, product_id, sort_order,
        product_name_snapshot, quantity, cost_price_snapshot, selling_price_snapshot, line_total
      ) VALUES (
        p_invoice_id, v_product_id, v_idx,
        v_item_name, v_qty, v_item_cost, v_item_selling, v_line_total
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
  ) INTO v_new_audit
  FROM public.invoices AS i WHERE i.id = p_invoice_id;

  INSERT INTO public.invoice_audit_log (invoice_id, actor_id, action, old_values, new_values)
  VALUES (p_invoice_id, v_actor_id, 'update', v_old_audit, v_new_audit);

  RETURN v_new_audit || pg_catalog.jsonb_build_object('id', p_invoice_id);
END;
$$;

-- 7.4 Soft-cancel or restore invoice (Admin only; never deletes; full audit snapshot)
CREATE OR REPLACE FUNCTION public.set_invoice_status(p_invoice_id uuid, p_status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_existing public.invoices%ROWTYPE;
  v_action text;
  v_old_audit jsonb;
  v_new_audit jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin privileges required' USING ERRCODE = '42501';
  END IF;

  IF p_status NOT IN ('active', 'cancelled') THEN
    RAISE EXCEPTION 'Invalid status: %', p_status USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_existing
  FROM public.invoices AS i
  WHERE i.id = p_invoice_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invoice not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_existing.status = p_status THEN
    RETURN pg_catalog.jsonb_build_object('id', p_invoice_id, 'status', p_status);
  END IF;

  v_action := CASE WHEN p_status = 'cancelled' THEN 'cancel' ELSE 'restore' END;

  -- Complete pre-change snapshot (invoice + items)
  SELECT pg_catalog.jsonb_build_object(
    'invoice_number', v_existing.invoice_number,
    'invoice_date', v_existing.invoice_date,
    'customer_id', v_existing.customer_id,
    'site_id', v_existing.site_id,
    'site_name_snapshot', v_existing.site_name_snapshot,
    'client_name_snapshot', v_existing.client_name_snapshot,
    'notes', v_existing.notes,
    'approval_name', v_existing.approval_name,
    'approval_font', v_existing.approval_font,
    'show_stamp', v_existing.show_stamp,
    'subtotal', v_existing.subtotal,
    'tax_enabled', v_existing.tax_enabled,
    'tax_rate', v_existing.tax_rate,
    'tax', v_existing.tax,
    'pre_labor', v_existing.pre_labor,
    'labor', v_existing.labor,
    'grand_total', v_existing.grand_total,
    'status', v_existing.status,
    'cancelled_at', v_existing.cancelled_at,
    'cancelled_by', v_existing.cancelled_by,
    'items', COALESCE((
      SELECT pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
          'id', ii.id,
          'product_id', ii.product_id,
          'sort_order', ii.sort_order,
          'product_name_snapshot', ii.product_name_snapshot,
          'quantity', ii.quantity,
          'selling_price_snapshot', ii.selling_price_snapshot,
          'cost_price_snapshot', ii.cost_price_snapshot,
          'line_total', ii.line_total
        ) ORDER BY ii.sort_order
      )
      FROM public.invoice_items AS ii WHERE ii.invoice_id = p_invoice_id
    ), '[]'::jsonb)
  ) INTO v_old_audit;

  UPDATE public.invoices
  SET status = p_status,
      cancelled_at = CASE WHEN p_status = 'cancelled' THEN pg_catalog.now() ELSE NULL END,
      cancelled_by = CASE WHEN p_status = 'cancelled' THEN v_actor_id ELSE NULL END,
      updated_by = v_actor_id
  WHERE id = p_invoice_id;

  -- Complete post-change snapshot (invoice + items)
  SELECT pg_catalog.jsonb_build_object(
    'invoice_number', i.invoice_number,
    'invoice_date', i.invoice_date,
    'customer_id', i.customer_id,
    'site_id', i.site_id,
    'site_name_snapshot', i.site_name_snapshot,
    'client_name_snapshot', i.client_name_snapshot,
    'notes', i.notes,
    'approval_name', i.approval_name,
    'approval_font', i.approval_font,
    'show_stamp', i.show_stamp,
    'subtotal', i.subtotal,
    'tax_enabled', i.tax_enabled,
    'tax_rate', i.tax_rate,
    'tax', i.tax,
    'pre_labor', i.pre_labor,
    'labor', i.labor,
    'grand_total', i.grand_total,
    'status', i.status,
    'cancelled_at', i.cancelled_at,
    'cancelled_by', i.cancelled_by,
    'items', COALESCE((
      SELECT pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
          'id', ii.id,
          'product_id', ii.product_id,
          'sort_order', ii.sort_order,
          'product_name_snapshot', ii.product_name_snapshot,
          'quantity', ii.quantity,
          'selling_price_snapshot', ii.selling_price_snapshot,
          'cost_price_snapshot', ii.cost_price_snapshot,
          'line_total', ii.line_total
        ) ORDER BY ii.sort_order
      )
      FROM public.invoice_items AS ii WHERE ii.invoice_id = p_invoice_id
    ), '[]'::jsonb)
  ) INTO v_new_audit
  FROM public.invoices AS i WHERE i.id = p_invoice_id;

  INSERT INTO public.invoice_audit_log (invoice_id, actor_id, action, old_values, new_values)
  VALUES (p_invoice_id, v_actor_id, v_action, v_old_audit, v_new_audit);

  RETURN pg_catalog.jsonb_build_object('id', p_invoice_id, 'status', p_status);
END;
$$;

-- 7.5 Admin Financial Report RPC (excludes cancelled invoices; never treats NULL cost as 0)
CREATE OR REPLACE FUNCTION public.get_financial_report(
  p_date_from date DEFAULT NULL,
  p_date_to date DEFAULT NULL,
  p_customer_id uuid DEFAULT NULL,
  p_site_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_summary jsonb;
  v_profit_data jsonb;
  v_monthly jsonb;
  v_top_customers jsonb;
  v_top_sites jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin privileges required' USING ERRCODE = '42501';
  END IF;

  -- Header KPIs from active invoices only
  SELECT pg_catalog.jsonb_build_object(
    'invoice_count', pg_catalog.count(*)::integer,
    'total_supplies_before_vat', COALESCE(pg_catalog.round(pg_catalog.sum(i.subtotal), 2), 0.00),
    'total_vat', COALESCE(pg_catalog.round(pg_catalog.sum(i.tax), 2), 0.00),
    'total_labor', COALESCE(pg_catalog.round(pg_catalog.sum(i.labor), 2), 0.00),
    'total_invoice_value', COALESCE(pg_catalog.round(pg_catalog.sum(i.grand_total), 2), 0.00),
    'average_invoice_value', CASE
      WHEN pg_catalog.count(*) > 0 THEN pg_catalog.round(pg_catalog.sum(i.grand_total) / pg_catalog.count(*), 2)
      ELSE 0.00
    END
  )
  INTO v_summary
  FROM public.invoices AS i
  WHERE i.status = 'active'
    AND (p_date_from IS NULL OR i.invoice_date >= p_date_from)
    AND (p_date_to IS NULL OR i.invoice_date <= p_date_to)
    AND (p_customer_id IS NULL OR i.customer_id = p_customer_id)
    AND (p_site_id IS NULL OR i.site_id = p_site_id);

  -- Product-only profit (strictly items with non-null cost_price_snapshot)
  SELECT pg_catalog.jsonb_build_object(
    'product_profit', COALESCE(pg_catalog.round(pg_catalog.sum(
      CASE
        WHEN ii.cost_price_snapshot IS NOT NULL
        THEN (ii.selling_price_snapshot - ii.cost_price_snapshot) * ii.quantity
        ELSE 0
      END
    ), 2), 0.00),
    'uncosted_items_count', pg_catalog.count(*) FILTER (WHERE ii.cost_price_snapshot IS NULL)::integer
  )
  INTO v_profit_data
  FROM public.invoice_items AS ii
  JOIN public.invoices AS i ON i.id = ii.invoice_id
  WHERE i.status = 'active'
    AND (p_date_from IS NULL OR i.invoice_date >= p_date_from)
    AND (p_date_to IS NULL OR i.invoice_date <= p_date_to)
    AND (p_customer_id IS NULL OR i.customer_id = p_customer_id)
    AND (p_site_id IS NULL OR i.site_id = p_site_id);

  -- Monthly breakdown
  SELECT COALESCE(pg_catalog.jsonb_agg(m ORDER BY m.month DESC), '[]'::jsonb)
  INTO v_monthly
  FROM (
    SELECT
      pg_catalog.to_char(i.invoice_date, 'YYYY-MM') AS month,
      pg_catalog.count(*)::integer AS invoice_count,
      COALESCE(pg_catalog.round(pg_catalog.sum(i.subtotal), 2), 0.00) AS total_supplies_before_vat,
      COALESCE(pg_catalog.round(pg_catalog.sum(i.tax), 2), 0.00) AS total_vat,
      COALESCE(pg_catalog.round(pg_catalog.sum(i.labor), 2), 0.00) AS total_labor,
      COALESCE(pg_catalog.round(pg_catalog.sum(i.grand_total), 2), 0.00) AS total_invoice_value
    FROM public.invoices AS i
    WHERE i.status = 'active'
      AND (p_date_from IS NULL OR i.invoice_date >= p_date_from)
      AND (p_date_to IS NULL OR i.invoice_date <= p_date_to)
      AND (p_customer_id IS NULL OR i.customer_id = p_customer_id)
      AND (p_site_id IS NULL OR i.site_id = p_site_id)
    GROUP BY pg_catalog.to_char(i.invoice_date, 'YYYY-MM')
  ) AS m;

  -- Top customers
  SELECT COALESCE(pg_catalog.jsonb_agg(c ORDER BY c.total_value DESC), '[]'::jsonb)
  INTO v_top_customers
  FROM (
    SELECT
      COALESCE(NULLIF(i.client_name_snapshot, ''), 'غير محدد') AS customer_name,
      pg_catalog.count(*)::integer AS invoice_count,
      COALESCE(pg_catalog.round(pg_catalog.sum(i.grand_total), 2), 0.00) AS total_value
    FROM public.invoices AS i
    WHERE i.status = 'active'
      AND (p_date_from IS NULL OR i.invoice_date >= p_date_from)
      AND (p_date_to IS NULL OR i.invoice_date <= p_date_to)
      AND (p_customer_id IS NULL OR i.customer_id = p_customer_id)
      AND (p_site_id IS NULL OR i.site_id = p_site_id)
    GROUP BY COALESCE(NULLIF(i.client_name_snapshot, ''), 'غير محدد')
    LIMIT 10
  ) AS c;

  -- Top sites
  SELECT COALESCE(pg_catalog.jsonb_agg(s ORDER BY s.total_value DESC), '[]'::jsonb)
  INTO v_top_sites
  FROM (
    SELECT
      i.site_name_snapshot AS site_name,
      pg_catalog.count(*)::integer AS invoice_count,
      COALESCE(pg_catalog.round(pg_catalog.sum(i.grand_total), 2), 0.00) AS total_value
    FROM public.invoices AS i
    WHERE i.status = 'active'
      AND (p_date_from IS NULL OR i.invoice_date >= p_date_from)
      AND (p_date_to IS NULL OR i.invoice_date <= p_date_to)
      AND (p_customer_id IS NULL OR i.customer_id = p_customer_id)
      AND (p_site_id IS NULL OR i.site_id = p_site_id)
    GROUP BY i.site_name_snapshot
    LIMIT 10
  ) AS s;

  RETURN (v_summary || v_profit_data) || pg_catalog.jsonb_build_object(
    'monthly', v_monthly,
    'top_customers', v_top_customers,
    'top_sites', v_top_sites
  );
END;
$$;

-- ----------------------------------------------------------------------------
-- 8. FUNCTION EXECUTION GRANTS (Revoke PUBLIC & anon; grant only required)
-- ----------------------------------------------------------------------------

REVOKE ALL ON FUNCTION
  public.set_updated_at(),
  public.prevent_role_self_escalation(),
  public.verify_invoice_subtotal_integrity(),
  public.current_user_role(),
  public.is_admin(),
  public.is_authenticated_staff(),
  public.peek_next_invoice_number(integer),
  public.create_invoice_with_items(jsonb),
  public.update_invoice_with_items(uuid, jsonb),
  public.set_invoice_status(uuid, text),
  public.get_financial_report(date, date, uuid, uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  public.current_user_role(),
  public.is_admin(),
  public.is_authenticated_staff(),
  public.peek_next_invoice_number(integer),
  public.create_invoice_with_items(jsonb),
  public.update_invoice_with_items(uuid, jsonb),
  public.set_invoice_status(uuid, text),
  public.get_financial_report(date, date, uuid, uuid)
TO authenticated;
