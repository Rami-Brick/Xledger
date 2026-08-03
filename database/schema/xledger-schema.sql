-- =============================================================================
-- Xledger — Database Schema Script
-- Run this on a fresh Supabase project to recreate the full database structure.
-- This script creates all tables, functions, triggers, views, and RLS policies.
-- No data is included — only structure.
-- Order: Tables → Functions → Triggers → Views → RLS
-- =============================================================================


-- =============================================================================
-- STEP 1: TABLES
-- =============================================================================

-- Profiles (linked to Supabase auth.users)
CREATE TABLE public.profiles (
  id         uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role       text NOT NULL DEFAULT 'viewer' CHECK (role = ANY (ARRAY['admin', 'viewer', 'mod'])),
  created_at timestamptz DEFAULT now()
);

-- Employees
CREATE TABLE public.employees (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at  timestamptz DEFAULT now(),
  name        text NOT NULL,
  role        text,
  base_salary numeric NOT NULL DEFAULT 0,
  pay_day     integer DEFAULT 25 CHECK (pay_day >= 1 AND pay_day <= 28),
  is_active   boolean DEFAULT true
);

-- Fixed Charges
CREATE TABLE public.fixed_charges (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at     timestamptz DEFAULT now(),
  name           text NOT NULL,
  default_amount numeric NOT NULL DEFAULT 0,
  is_active      boolean DEFAULT true
);

-- Products (for Fournisseurs category)
CREATE TABLE public.products (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at  timestamptz DEFAULT now(),
  name        text NOT NULL,
  description text,
  is_active   boolean DEFAULT true
);

-- Subcategories (for Transport and Packaging categories)
CREATE TABLE public.subcategories (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at timestamptz DEFAULT now(),
  category   text NOT NULL CHECK (category = ANY (ARRAY['Transport', 'Packaging'])),
  name       text NOT NULL,
  is_active  boolean DEFAULT true
);

-- Subscriptions
CREATE TABLE public.subscriptions (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at     timestamptz DEFAULT now(),
  name           text NOT NULL,
  default_amount numeric NOT NULL DEFAULT 0,
  is_active      boolean DEFAULT true
);

-- Loan Contacts (for Prêts category)
CREATE TABLE public.loan_contacts (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at  timestamptz DEFAULT now(),
  name        text NOT NULL,
  description text,
  is_active   boolean DEFAULT true
);

-- Transactions (core table)
CREATE TABLE public.transactions (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at      timestamptz DEFAULT now(),
  date            date NOT NULL,
  category        text NOT NULL CHECK (category = ANY (ARRAY[
                    'Salaires',
                    'Charges fixes',
                    'Fournisseurs',
                    'Transport',
                    'Packaging',
                    'Sponsoring',
                    'Subscriptions',
                    'Prêts',
                    'Divers',
                    'Recettes'
                  ])),
  amount          numeric NOT NULL,
  description     text,
  employee_id     uuid REFERENCES public.employees(id),
  fixed_charge_id uuid REFERENCES public.fixed_charges(id),
  product_id      uuid REFERENCES public.products(id),
  subcategory_id  uuid REFERENCES public.subcategories(id),
  subscription_id uuid REFERENCES public.subscriptions(id),
  loan_contact_id uuid REFERENCES public.loan_contacts(id),
  salary_month    date,
  is_internal     boolean NOT NULL DEFAULT false
);

COMMENT ON COLUMN public.transactions.is_internal IS
'Internal transaction flag. Internal loan entries stay visible in loan-specific views but are excluded from main finance views like dashboard, history, reports, and category overview totals.';

COMMENT ON COLUMN public.transactions.salary_month IS
'Salary period month for salary transactions. Stores the first day of the salary month, distinct from the real transaction entry/payment date.';

-- Audit Logs (immutable — no update or delete allowed)
CREATE TABLE public.logs (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at  timestamptz DEFAULT now(),
  user_id     uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  action      text NOT NULL CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
  table_name  text NOT NULL,
  record_id   uuid NOT NULL,
  old_data    jsonb,
  new_data    jsonb
);


-- =============================================================================
-- STEP 2: FUNCTIONS
-- =============================================================================

-- Role check: returns true if current user is admin
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'
  );
$$;

-- Role check: returns true if current user is admin or mod
CREATE OR REPLACE FUNCTION public.can_manage()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'mod')
  );
$$;

-- Auto-create profile row when a new auth user signs up
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  INSERT INTO public.profiles (id, role)
  VALUES (NEW.id, 'viewer');
  RETURN NEW;
END;
$$;

-- Audit log trigger function — captures INSERT, UPDATE, DELETE on any table
CREATE OR REPLACE FUNCTION public.log_action()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.logs (user_id, action, table_name, record_id, old_data, new_data)
    VALUES (auth.uid(), 'INSERT', TG_TABLE_NAME, NEW.id, NULL, to_jsonb(NEW));
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    INSERT INTO public.logs (user_id, action, table_name, record_id, old_data, new_data)
    VALUES (auth.uid(), 'UPDATE', TG_TABLE_NAME, NEW.id, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NEW;
  ELSIF TG_OP = 'DELETE' THEN
    INSERT INTO public.logs (user_id, action, table_name, record_id, old_data, new_data)
    VALUES (auth.uid(), 'DELETE', TG_TABLE_NAME, OLD.id, to_jsonb(OLD), NULL);
    RETURN OLD;
  END IF;
END;
$$;


-- =============================================================================
-- STEP 3: TRIGGERS
-- =============================================================================

-- Auto-create profile on signup
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_user();

-- Audit log triggers on all data tables
CREATE TRIGGER log_transactions
  AFTER INSERT OR UPDATE OR DELETE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_employees
  AFTER INSERT OR UPDATE OR DELETE ON public.employees
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_fixed_charges
  AFTER INSERT OR UPDATE OR DELETE ON public.fixed_charges
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_products
  AFTER INSERT OR UPDATE OR DELETE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_subcategories
  AFTER INSERT OR UPDATE OR DELETE ON public.subcategories
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_subscriptions
  AFTER INSERT OR UPDATE OR DELETE ON public.subscriptions
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_loan_contacts
  AFTER INSERT OR UPDATE OR DELETE ON public.loan_contacts
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE TRIGGER log_profiles
  AFTER INSERT OR UPDATE OR DELETE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.log_action();


-- =============================================================================
-- STEP 4: VIEWS
-- =============================================================================

-- Employee salary status for the current month
CREATE OR REPLACE VIEW public.employee_salary_status AS
SELECT
  e.id AS employee_id,
  e.name,
  e.role,
  e.base_salary,
  e.pay_day,
  date_trunc('month', CURRENT_DATE::timestamptz)::date AS current_month,
  COALESCE(SUM(ABS(t.amount)), 0) AS paid_this_month,
  (e.base_salary - COALESCE(SUM(ABS(t.amount)), 0)) AS remaining
FROM public.employees e
LEFT JOIN public.transactions t
  ON t.employee_id = e.id
  AND t.category = 'Salaires'
  AND date_trunc('month', t.date::timestamptz) = date_trunc('month', CURRENT_DATE::timestamptz)
WHERE e.is_active = true
GROUP BY e.id, e.name, e.role, e.base_salary, e.pay_day;

-- Monthly summary (revenue, expenses, net per month)
CREATE OR REPLACE VIEW public.monthly_summary AS
SELECT
  date_trunc('month', date::timestamptz)::date AS month,
  COALESCE(SUM(CASE WHEN amount > 0 THEN amount ELSE 0 END), 0) AS total_revenue,
  COALESCE(SUM(CASE WHEN amount < 0 THEN ABS(amount) ELSE 0 END), 0) AS total_expenses,
  COALESCE(SUM(amount), 0) AS net
FROM public.transactions
WHERE is_internal = false
GROUP BY date_trunc('month', date::timestamptz)
ORDER BY date_trunc('month', date::timestamptz)::date DESC;

-- Current month expenses broken down by category
CREATE OR REPLACE VIEW public.current_month_by_category AS
SELECT
  category,
  COUNT(*) AS transaction_count,
  COALESCE(SUM(ABS(amount)), 0) AS total_amount
FROM public.transactions
WHERE
  date_trunc('month', date::timestamptz) = date_trunc('month', CURRENT_DATE::timestamptz)
  AND amount < 0
  AND is_internal = false
GROUP BY category
ORDER BY COALESCE(SUM(ABS(amount)), 0) DESC;


-- =============================================================================
-- STEP 5: ROW LEVEL SECURITY
-- =============================================================================

-- Enable RLS on all tables
ALTER TABLE public.profiles      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.employees     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fixed_charges ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subcategories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loan_contacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.logs          ENABLE ROW LEVEL SECURITY;

-- ---- profiles ----
CREATE POLICY auth_read_profiles
  ON public.profiles FOR SELECT USING (true);

CREATE POLICY auth_update_own_profile
  ON public.profiles FOR UPDATE
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- ---- employees ----
CREATE POLICY read_employees
  ON public.employees FOR SELECT USING (true);

CREATE POLICY manage_write_employees
  ON public.employees FOR INSERT
  WITH CHECK (can_manage());

CREATE POLICY manage_update_employees
  ON public.employees FOR UPDATE
  USING (can_manage());

CREATE POLICY manage_delete_employees
  ON public.employees FOR DELETE
  USING (can_manage());

-- ---- fixed_charges ----
CREATE POLICY read_fixed_charges
  ON public.fixed_charges FOR SELECT USING (true);

CREATE POLICY manage_write_fixed_charges
  ON public.fixed_charges FOR INSERT
  WITH CHECK (can_manage());

CREATE POLICY manage_update_fixed_charges
  ON public.fixed_charges FOR UPDATE
  USING (can_manage());

CREATE POLICY manage_delete_fixed_charges
  ON public.fixed_charges FOR DELETE
  USING (can_manage());

-- ---- products ----
CREATE POLICY read_products
  ON public.products FOR SELECT USING (true);

CREATE POLICY manage_write_products
  ON public.products FOR INSERT
  WITH CHECK (can_manage());

CREATE POLICY manage_update_products
  ON public.products FOR UPDATE
  USING (can_manage());

CREATE POLICY manage_delete_products
  ON public.products FOR DELETE
  USING (can_manage());

-- ---- subcategories ----
CREATE POLICY read_subcategories
  ON public.subcategories FOR SELECT USING (true);

CREATE POLICY manage_write_subcategories
  ON public.subcategories FOR INSERT
  WITH CHECK (can_manage());

CREATE POLICY manage_update_subcategories
  ON public.subcategories FOR UPDATE
  USING (can_manage());

CREATE POLICY manage_delete_subcategories
  ON public.subcategories FOR DELETE
  USING (can_manage());

-- ---- subscriptions ----
CREATE POLICY read_subscriptions
  ON public.subscriptions FOR SELECT USING (true);

CREATE POLICY manage_write_subscriptions
  ON public.subscriptions FOR INSERT
  WITH CHECK (can_manage());

CREATE POLICY manage_update_subscriptions
  ON public.subscriptions FOR UPDATE
  USING (can_manage());

CREATE POLICY manage_delete_subscriptions
  ON public.subscriptions FOR DELETE
  USING (can_manage());

-- ---- loan_contacts ----
CREATE POLICY read_loan_contacts
  ON public.loan_contacts FOR SELECT USING (true);

CREATE POLICY manage_write_loan_contacts
  ON public.loan_contacts FOR INSERT
  WITH CHECK (can_manage());

CREATE POLICY manage_update_loan_contacts
  ON public.loan_contacts FOR UPDATE
  USING (can_manage());

CREATE POLICY manage_delete_loan_contacts
  ON public.loan_contacts FOR DELETE
  USING (can_manage());

-- ---- transactions ----
CREATE POLICY read_transactions
  ON public.transactions FOR SELECT USING (true);

CREATE POLICY admin_insert_transactions
  ON public.transactions FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY admin_update_transactions
  ON public.transactions FOR UPDATE
  USING (is_admin());

CREATE POLICY admin_delete_transactions
  ON public.transactions FOR DELETE
  USING (is_admin());

-- ---- logs (immutable — read only for admin and mod) ----
CREATE POLICY read_logs
  ON public.logs FOR SELECT
  USING (can_manage());

-- No INSERT policy needed (trigger uses SECURITY DEFINER)
-- No UPDATE policy (immutable)
-- No DELETE policy (immutable)


-- =============================================================================
-- STEP 6: FIXED CHARGE REQUESTS
-- =============================================================================

ALTER TABLE public.fixed_charges
  ADD COLUMN IF NOT EXISTS schedule_enabled boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS recurrence_frequency text NOT NULL DEFAULT 'monthly',
  ADD COLUMN IF NOT EXISTS recurrence_interval integer NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS schedule_start_date date,
  ADD COLUMN IF NOT EXISTS due_day_of_week integer,
  ADD COLUMN IF NOT EXISTS due_day_of_month integer,
  ADD COLUMN IF NOT EXISTS due_month integer,
  ADD COLUMN IF NOT EXISTS due_day_mode text NOT NULL DEFAULT 'day_of_month',
  ADD COLUMN IF NOT EXISTS generate_days_ahead integer NOT NULL DEFAULT 45;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_recurrence_frequency_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_recurrence_frequency_check
      CHECK (recurrence_frequency IN ('weekly', 'monthly', 'yearly'));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_recurrence_interval_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_recurrence_interval_check
      CHECK (recurrence_interval >= 1);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_due_day_of_week_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_due_day_of_week_check
      CHECK (due_day_of_week IS NULL OR due_day_of_week BETWEEN 1 AND 7);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_due_day_of_month_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_due_day_of_month_check
      CHECK (due_day_of_month IS NULL OR due_day_of_month BETWEEN 1 AND 31);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_due_month_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_due_month_check
      CHECK (due_month IS NULL OR due_month BETWEEN 1 AND 12);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_due_day_mode_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_due_day_mode_check
      CHECK (due_day_mode IN ('day_of_month', 'last_day_of_month'));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_generate_days_ahead_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_generate_days_ahead_check
      CHECK (generate_days_ahead BETWEEN 0 AND 730);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fixed_charges_schedule_config_check'
  ) THEN
    ALTER TABLE public.fixed_charges
      ADD CONSTRAINT fixed_charges_schedule_config_check
      CHECK (
        schedule_enabled = false
        OR (
          schedule_start_date IS NOT NULL
          AND (
            (
              recurrence_frequency = 'weekly'
              AND due_day_of_week IS NOT NULL
            )
            OR (
              recurrence_frequency = 'monthly'
              AND (
                due_day_mode = 'last_day_of_month'
                OR due_day_of_month IS NOT NULL
              )
            )
            OR (
              recurrence_frequency = 'yearly'
              AND due_month IS NOT NULL
              AND (
                due_day_mode = 'last_day_of_month'
                OR due_day_of_month IS NOT NULL
              )
            )
          )
        )
      );
  END IF;
END $$;

COMMENT ON COLUMN public.fixed_charges.schedule_enabled IS
  'When true, this fixed charge can generate pending approval requests.';
COMMENT ON COLUMN public.fixed_charges.recurrence_frequency IS
  'Recurrence unit: weekly, monthly, or yearly.';
COMMENT ON COLUMN public.fixed_charges.recurrence_interval IS
  'Every N recurrence units. Example: 3 with monthly means every 3 months.';
COMMENT ON COLUMN public.fixed_charges.schedule_start_date IS
  'First date from which request generation is allowed.';
COMMENT ON COLUMN public.fixed_charges.due_day_of_week IS
  'ISO weekday for weekly charges: 1 Monday through 7 Sunday.';
COMMENT ON COLUMN public.fixed_charges.due_day_of_month IS
  'Day of month for monthly/yearly charges. If the month is shorter, app logic should clamp to month end.';
COMMENT ON COLUMN public.fixed_charges.due_month IS
  'Month number for yearly charges: 1 January through 12 December.';
COMMENT ON COLUMN public.fixed_charges.due_day_mode IS
  'day_of_month uses due_day_of_month; last_day_of_month uses the final day of the due month.';
COMMENT ON COLUMN public.fixed_charges.generate_days_ahead IS
  'How far ahead the app should create/display pending fixed-charge requests.';

CREATE TABLE IF NOT EXISTS public.fixed_charge_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  fixed_charge_id uuid NOT NULL REFERENCES public.fixed_charges (id) ON DELETE CASCADE,
  due_date date NOT NULL,
  suggested_amount numeric NOT NULL CHECK (suggested_amount > 0),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'skipped')),
  approved_amount numeric CHECK (approved_amount IS NULL OR approved_amount > 0),
  status_changed_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  status_changed_at timestamptz,
  decision_note text,
  UNIQUE (fixed_charge_id, due_date)
);

COMMENT ON TABLE public.fixed_charge_requests IS
  'Pending recurring fixed-charge items. Approving one creates a real Charges fixes transaction.';
COMMENT ON COLUMN public.fixed_charge_requests.due_date IS
  'Business date for the charge. Approved transactions should use this value as transactions.date.';
COMMENT ON COLUMN public.fixed_charge_requests.suggested_amount IS
  'Amount proposed from fixed_charges.default_amount at generation time.';
COMMENT ON COLUMN public.fixed_charge_requests.status IS
  'pending = needs action, approved = transaction created, skipped = not paid this period.';
COMMENT ON COLUMN public.fixed_charge_requests.approved_amount IS
  'Final amount used when approving, allowing the approver to override the suggestion.';
COMMENT ON COLUMN public.fixed_charge_requests.status_changed_by IS
  'Admin/mod who approved or skipped the request.';
COMMENT ON COLUMN public.fixed_charge_requests.status_changed_at IS
  'Timestamp of approval or skip action.';
COMMENT ON COLUMN public.fixed_charge_requests.decision_note IS
  'Optional note for skipped/changed requests.';

ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS fixed_charge_request_id uuid
    REFERENCES public.fixed_charge_requests (id) ON DELETE SET NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'transactions_fixed_charge_request_id_key'
  ) THEN
    ALTER TABLE public.transactions
      ADD CONSTRAINT transactions_fixed_charge_request_id_key
      UNIQUE (fixed_charge_request_id);
  END IF;
END $$;

COMMENT ON COLUMN public.transactions.fixed_charge_request_id IS
  'Links an approved recurring fixed-charge request to the created transaction.';

CREATE INDEX IF NOT EXISTS fixed_charge_requests_status_due_date_idx
  ON public.fixed_charge_requests (status, due_date);

CREATE INDEX IF NOT EXISTS fixed_charge_requests_fixed_charge_due_date_idx
  ON public.fixed_charge_requests (fixed_charge_id, due_date);

CREATE INDEX IF NOT EXISTS transactions_fixed_charge_date_idx
  ON public.transactions (fixed_charge_id, date)
  WHERE fixed_charge_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS set_fixed_charge_requests_updated_at ON public.fixed_charge_requests;
CREATE TRIGGER set_fixed_charge_requests_updated_at
  BEFORE UPDATE ON public.fixed_charge_requests
  FOR EACH ROW
  EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS log_fixed_charge_requests ON public.fixed_charge_requests;
CREATE TRIGGER log_fixed_charge_requests
  AFTER INSERT OR UPDATE OR DELETE ON public.fixed_charge_requests
  FOR EACH ROW EXECUTE FUNCTION public.log_action();

CREATE OR REPLACE FUNCTION public.can_edit_transactions()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE id = auth.uid()
      AND role::text IN ('admin', 'mod')
  );
$$;

COMMENT ON FUNCTION public.can_edit_transactions() IS
  'Returns true when the current authenticated user is an admin or mod.';

REVOKE ALL ON FUNCTION public.can_edit_transactions() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_edit_transactions() TO authenticated;

ALTER TABLE public.fixed_charge_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS read_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY read_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR SELECT
  TO authenticated
  USING (public.can_edit_transactions());

DROP POLICY IF EXISTS insert_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY insert_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR INSERT
  TO authenticated
  WITH CHECK (public.can_edit_transactions());

DROP POLICY IF EXISTS update_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY update_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR UPDATE
  TO authenticated
  USING (public.can_edit_transactions())
  WITH CHECK (public.can_edit_transactions());

DROP POLICY IF EXISTS delete_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY delete_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR DELETE
  TO authenticated
  USING (public.can_edit_transactions());

DROP POLICY IF EXISTS insert_fixed_charge_approval_transactions_for_admin_and_mod
  ON public.transactions;
CREATE POLICY insert_fixed_charge_approval_transactions_for_admin_and_mod
  ON public.transactions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.can_edit_transactions()
    AND category = 'Charges fixes'
    AND amount < 0
    AND fixed_charge_id IS NOT NULL
    AND fixed_charge_request_id IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.fixed_charge_requests AS request
      WHERE request.id = transactions.fixed_charge_request_id
        AND request.fixed_charge_id = transactions.fixed_charge_id
        AND request.due_date = transactions.date
        AND request.status = 'pending'
    )
  );

GRANT SELECT, INSERT, UPDATE, DELETE ON public.fixed_charge_requests TO authenticated;

CREATE OR REPLACE FUNCTION public.reopen_fixed_charge_request_on_transaction_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.fixed_charge_request_id IS NOT NULL THEN
    UPDATE public.fixed_charge_requests
    SET
      status = 'pending',
      approved_amount = NULL,
      status_changed_by = NULL,
      status_changed_at = NULL,
      decision_note = NULL
    WHERE id = OLD.fixed_charge_request_id
      AND status = 'approved';
  END IF;

  RETURN OLD;
END;
$$;

COMMENT ON FUNCTION public.reopen_fixed_charge_request_on_transaction_delete() IS
  'Resets an approved fixed-charge request to pending when its linked transaction is deleted.';

REVOKE ALL ON FUNCTION public.reopen_fixed_charge_request_on_transaction_delete() FROM PUBLIC;

DROP TRIGGER IF EXISTS reopen_fixed_charge_request_after_transaction_delete
  ON public.transactions;

CREATE TRIGGER reopen_fixed_charge_request_after_transaction_delete
  AFTER DELETE ON public.transactions
  FOR EACH ROW
  WHEN (OLD.fixed_charge_request_id IS NOT NULL)
  EXECUTE FUNCTION public.reopen_fixed_charge_request_on_transaction_delete();


-- =============================================================================
-- STEP 7: BRANCHES
-- =============================================================================

CREATE TABLE IF NOT EXISTS public.branches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  name text NOT NULL,
  slug text NOT NULL UNIQUE,
  country_code text NOT NULL,
  currency_code text NOT NULL,
  is_active boolean NOT NULL DEFAULT true
);

COMMENT ON TABLE public.branches IS
  'Business branches. Each row is one operating country/legal sub-entity.';
COMMENT ON COLUMN public.branches.slug IS
  'Stable machine identifier used by the frontend, for example tunisia or libya.';
COMMENT ON COLUMN public.branches.currency_code IS
  'ISO 4217 currency code displayed for amounts in this branch.';

INSERT INTO public.branches (slug, name, country_code, currency_code)
VALUES
  ('tunisia', 'Tunisia', 'TN', 'TND'),
  ('libya', 'Libya', 'LY', 'LYD')
ON CONFLICT (slug) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.branch_memberships (
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  branch_id uuid NOT NULL REFERENCES public.branches (id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, branch_id)
);

COMMENT ON TABLE public.branch_memberships IS
  'Membership only. The user role still lives in profiles.role and applies in every branch they are a member of.';

CREATE INDEX IF NOT EXISTS branch_memberships_branch_id_idx
  ON public.branch_memberships (branch_id);

INSERT INTO public.branch_memberships (user_id, branch_id)
SELECT u.id, b.id
FROM auth.users u
CROSS JOIN public.branches b
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE id = auth.uid()
      AND role = 'admin'
  );
$$;

COMMENT ON FUNCTION public.is_admin() IS
  'Returns true when the current authenticated user has profiles.role = admin. Used by transactions write policies.';

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;

CREATE OR REPLACE FUNCTION public.can_manage()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE id = auth.uid()
      AND role IN ('admin', 'mod')
  );
$$;

COMMENT ON FUNCTION public.can_manage() IS
  'Returns true when the current authenticated user is an admin or mod.';

REVOKE ALL ON FUNCTION public.can_manage() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_manage() TO authenticated;

CREATE OR REPLACE FUNCTION public.is_branch_member(b uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.branch_memberships m
    WHERE m.user_id = auth.uid()
      AND m.branch_id = b
  );
$$;

COMMENT ON FUNCTION public.is_branch_member(uuid) IS
  'True when the current authenticated user is a member of the given branch.';

REVOKE ALL ON FUNCTION public.is_branch_member(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_branch_member(uuid) TO authenticated;

ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.employees
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.fixed_charges
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.fixed_charge_requests
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.subscriptions
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.subcategories
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.loan_contacts
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

ALTER TABLE public.logs
  ADD COLUMN IF NOT EXISTS branch_id uuid REFERENCES public.branches (id);

UPDATE public.transactions
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.employees
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.products
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.fixed_charges
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.fixed_charge_requests
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.subscriptions
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.subcategories
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.loan_contacts
   SET branch_id = (SELECT id FROM public.branches WHERE slug = 'tunisia')
 WHERE branch_id IS NULL;

UPDATE public.logs l
   SET branch_id = t.branch_id
  FROM public.transactions t
 WHERE l.branch_id IS NULL
   AND l.table_name = 'transactions'
   AND l.record_id = t.id;

UPDATE public.logs l
   SET branch_id = e.branch_id
  FROM public.employees e
 WHERE l.branch_id IS NULL
   AND l.table_name = 'employees'
   AND l.record_id = e.id;

UPDATE public.logs l
   SET branch_id = p.branch_id
  FROM public.products p
 WHERE l.branch_id IS NULL
   AND l.table_name = 'products'
   AND l.record_id = p.id;

UPDATE public.logs l
   SET branch_id = fc.branch_id
  FROM public.fixed_charges fc
 WHERE l.branch_id IS NULL
   AND l.table_name = 'fixed_charges'
   AND l.record_id = fc.id;

UPDATE public.logs l
   SET branch_id = fcr.branch_id
  FROM public.fixed_charge_requests fcr
 WHERE l.branch_id IS NULL
   AND l.table_name = 'fixed_charge_requests'
   AND l.record_id = fcr.id;

UPDATE public.logs l
   SET branch_id = s.branch_id
  FROM public.subscriptions s
 WHERE l.branch_id IS NULL
   AND l.table_name = 'subscriptions'
   AND l.record_id = s.id;

UPDATE public.logs l
   SET branch_id = sc.branch_id
  FROM public.subcategories sc
 WHERE l.branch_id IS NULL
   AND l.table_name = 'subcategories'
   AND l.record_id = sc.id;

UPDATE public.logs l
   SET branch_id = lc.branch_id
  FROM public.loan_contacts lc
 WHERE l.branch_id IS NULL
   AND l.table_name = 'loan_contacts'
   AND l.record_id = lc.id;

ALTER TABLE public.transactions          ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.employees             ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.products              ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.fixed_charges         ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.fixed_charge_requests ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.subscriptions         ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.subcategories         ALTER COLUMN branch_id SET NOT NULL;
ALTER TABLE public.loan_contacts         ALTER COLUMN branch_id SET NOT NULL;

ALTER TABLE public.employees
  ADD CONSTRAINT employees_id_branch_id_key UNIQUE (id, branch_id);

ALTER TABLE public.products
  ADD CONSTRAINT products_id_branch_id_key UNIQUE (id, branch_id);

ALTER TABLE public.subcategories
  ADD CONSTRAINT subcategories_id_branch_id_key UNIQUE (id, branch_id);

ALTER TABLE public.subscriptions
  ADD CONSTRAINT subscriptions_id_branch_id_key UNIQUE (id, branch_id);

ALTER TABLE public.loan_contacts
  ADD CONSTRAINT loan_contacts_id_branch_id_key UNIQUE (id, branch_id);

ALTER TABLE public.fixed_charges
  ADD CONSTRAINT fixed_charges_id_branch_id_key UNIQUE (id, branch_id);

ALTER TABLE public.fixed_charge_requests
  ADD CONSTRAINT fixed_charge_requests_id_branch_id_key UNIQUE (id, branch_id);

DO $$
DECLARE
  fk_name text;
  child_cols text[] := ARRAY[
    'employee_id',
    'product_id',
    'subcategory_id',
    'subscription_id',
    'loan_contact_id',
    'fixed_charge_id',
    'fixed_charge_request_id'
  ];
  col text;
BEGIN
  FOREACH col IN ARRAY child_cols LOOP
    SELECT con.conname INTO fk_name
      FROM pg_constraint con
      JOIN pg_class rel ON rel.oid = con.conrelid
      JOIN pg_namespace nsp ON nsp.oid = rel.relnamespace
      JOIN pg_attribute att ON att.attrelid = rel.oid
                            AND att.attnum = ANY (con.conkey)
     WHERE nsp.nspname = 'public'
       AND rel.relname = 'transactions'
       AND con.contype = 'f'
       AND att.attname = col
       AND array_length(con.conkey, 1) = 1;
    IF fk_name IS NOT NULL THEN
      EXECUTE format('ALTER TABLE public.transactions DROP CONSTRAINT %I', fk_name);
    END IF;
  END LOOP;
END $$;

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_employee_branch_fk
  FOREIGN KEY (employee_id, branch_id)
  REFERENCES public.employees (id, branch_id);

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_product_branch_fk
  FOREIGN KEY (product_id, branch_id)
  REFERENCES public.products (id, branch_id);

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_subcategory_branch_fk
  FOREIGN KEY (subcategory_id, branch_id)
  REFERENCES public.subcategories (id, branch_id);

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_subscription_branch_fk
  FOREIGN KEY (subscription_id, branch_id)
  REFERENCES public.subscriptions (id, branch_id);

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_loan_contact_branch_fk
  FOREIGN KEY (loan_contact_id, branch_id)
  REFERENCES public.loan_contacts (id, branch_id);

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_fixed_charge_branch_fk
  FOREIGN KEY (fixed_charge_id, branch_id)
  REFERENCES public.fixed_charges (id, branch_id);

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_fixed_charge_request_branch_fk
  FOREIGN KEY (fixed_charge_request_id, branch_id)
  REFERENCES public.fixed_charge_requests (id, branch_id)
  ON DELETE SET NULL;

DO $$
DECLARE
  fk_name text;
BEGIN
  SELECT con.conname INTO fk_name
    FROM pg_constraint con
    JOIN pg_class rel ON rel.oid = con.conrelid
    JOIN pg_namespace nsp ON nsp.oid = rel.relnamespace
    JOIN pg_attribute att ON att.attrelid = rel.oid
                          AND att.attnum = ANY (con.conkey)
   WHERE nsp.nspname = 'public'
     AND rel.relname = 'fixed_charge_requests'
     AND con.contype = 'f'
     AND att.attname = 'fixed_charge_id'
     AND array_length(con.conkey, 1) = 1;
  IF fk_name IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.fixed_charge_requests DROP CONSTRAINT %I', fk_name);
  END IF;
END $$;

ALTER TABLE public.fixed_charge_requests
  ADD CONSTRAINT fixed_charge_requests_fixed_charge_branch_fk
  FOREIGN KEY (fixed_charge_id, branch_id)
  REFERENCES public.fixed_charges (id, branch_id)
  ON DELETE CASCADE;

CREATE INDEX IF NOT EXISTS transactions_branch_id_idx
  ON public.transactions (branch_id);
CREATE INDEX IF NOT EXISTS employees_branch_id_idx
  ON public.employees (branch_id);
CREATE INDEX IF NOT EXISTS products_branch_id_idx
  ON public.products (branch_id);
CREATE INDEX IF NOT EXISTS fixed_charges_branch_id_idx
  ON public.fixed_charges (branch_id);
CREATE INDEX IF NOT EXISTS fixed_charge_requests_branch_id_idx
  ON public.fixed_charge_requests (branch_id);
CREATE INDEX IF NOT EXISTS subscriptions_branch_id_idx
  ON public.subscriptions (branch_id);
CREATE INDEX IF NOT EXISTS subcategories_branch_id_idx
  ON public.subcategories (branch_id);
CREATE INDEX IF NOT EXISTS loan_contacts_branch_id_idx
  ON public.loan_contacts (branch_id);
CREATE INDEX IF NOT EXISTS logs_branch_id_idx
  ON public.logs (branch_id);
CREATE INDEX IF NOT EXISTS transactions_branch_date_idx
  ON public.transactions (branch_id, date DESC);

DO $$
DECLARE
  uq_name text;
BEGIN
  SELECT con.conname INTO uq_name
    FROM pg_constraint con
    JOIN pg_class rel ON rel.oid = con.conrelid
    JOIN pg_namespace nsp ON nsp.oid = rel.relnamespace
   WHERE nsp.nspname = 'public'
     AND rel.relname = 'fixed_charge_requests'
     AND con.contype = 'u'
     AND con.conkey = (
       SELECT array_agg(att.attnum ORDER BY att.attnum)
         FROM pg_attribute att
        WHERE att.attrelid = rel.oid
          AND att.attname IN ('fixed_charge_id', 'due_date')
     );
  IF uq_name IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.fixed_charge_requests DROP CONSTRAINT %I', uq_name);
  END IF;
END $$;

ALTER TABLE public.fixed_charge_requests
  ADD CONSTRAINT fixed_charge_requests_branch_fixed_charge_due_date_key
  UNIQUE (branch_id, fixed_charge_id, due_date);

CREATE OR REPLACE FUNCTION public.log_action()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  new_json jsonb;
  old_json jsonb;
  new_branch uuid;
  old_branch uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    new_json := to_jsonb(NEW);
    new_branch := nullif(new_json ->> 'branch_id', '')::uuid;
    INSERT INTO public.logs (user_id, action, table_name, record_id, old_data, new_data, branch_id)
    VALUES (auth.uid(), 'INSERT', TG_TABLE_NAME, NEW.id, NULL, new_json, new_branch);
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    new_json := to_jsonb(NEW);
    old_json := to_jsonb(OLD);
    new_branch := nullif(new_json ->> 'branch_id', '')::uuid;
    INSERT INTO public.logs (user_id, action, table_name, record_id, old_data, new_data, branch_id)
    VALUES (auth.uid(), 'UPDATE', TG_TABLE_NAME, NEW.id, old_json, new_json, new_branch);
    RETURN NEW;
  ELSIF TG_OP = 'DELETE' THEN
    old_json := to_jsonb(OLD);
    old_branch := nullif(old_json ->> 'branch_id', '')::uuid;
    INSERT INTO public.logs (user_id, action, table_name, record_id, old_data, new_data, branch_id)
    VALUES (auth.uid(), 'DELETE', TG_TABLE_NAME, OLD.id, old_json, NULL, old_branch);
    RETURN OLD;
  END IF;

  RETURN NULL;
END;
$$;

DROP POLICY IF EXISTS read_transactions ON public.transactions;
CREATE POLICY read_transactions
  ON public.transactions
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS admin_insert_transactions ON public.transactions;
CREATE POLICY admin_insert_transactions
  ON public.transactions
  FOR INSERT
  WITH CHECK (
    public.is_admin()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS admin_update_transactions ON public.transactions;
CREATE POLICY admin_update_transactions
  ON public.transactions
  FOR UPDATE
  USING (
    public.is_admin()
    AND public.is_branch_member(branch_id)
  )
  WITH CHECK (
    public.is_admin()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS admin_delete_transactions ON public.transactions;
CREATE POLICY admin_delete_transactions
  ON public.transactions
  FOR DELETE
  USING (
    public.is_admin()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS update_transactions_for_admin_and_mod ON public.transactions;
CREATE POLICY update_transactions_for_admin_and_mod
  ON public.transactions
  FOR UPDATE
  TO authenticated
  USING (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  )
  WITH CHECK (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS insert_fixed_charge_approval_transactions_for_admin_and_mod
  ON public.transactions;
CREATE POLICY insert_fixed_charge_approval_transactions_for_admin_and_mod
  ON public.transactions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
    AND category = 'Charges fixes'
    AND amount < 0
    AND fixed_charge_id IS NOT NULL
    AND fixed_charge_request_id IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.fixed_charge_requests AS request
      WHERE request.id = transactions.fixed_charge_request_id
        AND request.fixed_charge_id = transactions.fixed_charge_id
        AND request.due_date = transactions.date
        AND request.status = 'pending'
        AND request.branch_id = transactions.branch_id
    )
  );

DROP POLICY IF EXISTS read_employees ON public.employees;
CREATE POLICY read_employees
  ON public.employees
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_write_employees ON public.employees;
CREATE POLICY manage_write_employees
  ON public.employees
  FOR INSERT
  WITH CHECK (
    public.can_manage()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS manage_update_employees ON public.employees;
CREATE POLICY manage_update_employees
  ON public.employees
  FOR UPDATE
  USING (
    public.can_manage()
    AND public.is_branch_member(branch_id)
  )
  WITH CHECK (
    public.can_manage()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS manage_delete_employees ON public.employees;
CREATE POLICY manage_delete_employees
  ON public.employees
  FOR DELETE
  USING (
    public.can_manage()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS read_products ON public.products;
CREATE POLICY read_products
  ON public.products
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_write_products ON public.products;
CREATE POLICY manage_write_products
  ON public.products
  FOR INSERT
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_update_products ON public.products;
CREATE POLICY manage_update_products
  ON public.products
  FOR UPDATE
  USING (public.can_manage() AND public.is_branch_member(branch_id))
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_delete_products ON public.products;
CREATE POLICY manage_delete_products
  ON public.products
  FOR DELETE
  USING (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS read_fixed_charges ON public.fixed_charges;
CREATE POLICY read_fixed_charges
  ON public.fixed_charges
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_write_fixed_charges ON public.fixed_charges;
CREATE POLICY manage_write_fixed_charges
  ON public.fixed_charges
  FOR INSERT
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_update_fixed_charges ON public.fixed_charges;
CREATE POLICY manage_update_fixed_charges
  ON public.fixed_charges
  FOR UPDATE
  USING (public.can_manage() AND public.is_branch_member(branch_id))
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_delete_fixed_charges ON public.fixed_charges;
CREATE POLICY manage_delete_fixed_charges
  ON public.fixed_charges
  FOR DELETE
  USING (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS read_subcategories ON public.subcategories;
CREATE POLICY read_subcategories
  ON public.subcategories
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_write_subcategories ON public.subcategories;
CREATE POLICY manage_write_subcategories
  ON public.subcategories
  FOR INSERT
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_update_subcategories ON public.subcategories;
CREATE POLICY manage_update_subcategories
  ON public.subcategories
  FOR UPDATE
  USING (public.can_manage() AND public.is_branch_member(branch_id))
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_delete_subcategories ON public.subcategories;
CREATE POLICY manage_delete_subcategories
  ON public.subcategories
  FOR DELETE
  USING (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS read_subscriptions ON public.subscriptions;
CREATE POLICY read_subscriptions
  ON public.subscriptions
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_write_subscriptions ON public.subscriptions;
CREATE POLICY manage_write_subscriptions
  ON public.subscriptions
  FOR INSERT
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_update_subscriptions ON public.subscriptions;
CREATE POLICY manage_update_subscriptions
  ON public.subscriptions
  FOR UPDATE
  USING (public.can_manage() AND public.is_branch_member(branch_id))
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_delete_subscriptions ON public.subscriptions;
CREATE POLICY manage_delete_subscriptions
  ON public.subscriptions
  FOR DELETE
  USING (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS read_loan_contacts ON public.loan_contacts;
CREATE POLICY read_loan_contacts
  ON public.loan_contacts
  FOR SELECT
  USING (public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_write_loan_contacts ON public.loan_contacts;
CREATE POLICY manage_write_loan_contacts
  ON public.loan_contacts
  FOR INSERT
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_update_loan_contacts ON public.loan_contacts;
CREATE POLICY manage_update_loan_contacts
  ON public.loan_contacts
  FOR UPDATE
  USING (public.can_manage() AND public.is_branch_member(branch_id))
  WITH CHECK (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS manage_delete_loan_contacts ON public.loan_contacts;
CREATE POLICY manage_delete_loan_contacts
  ON public.loan_contacts
  FOR DELETE
  USING (public.can_manage() AND public.is_branch_member(branch_id));

DROP POLICY IF EXISTS read_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY read_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR SELECT
  TO authenticated
  USING (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS insert_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY insert_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS update_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY update_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR UPDATE
  TO authenticated
  USING (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  )
  WITH CHECK (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS delete_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests;
CREATE POLICY delete_fixed_charge_requests_for_admin_and_mod
  ON public.fixed_charge_requests
  FOR DELETE
  TO authenticated
  USING (
    public.can_edit_transactions()
    AND public.is_branch_member(branch_id)
  );

DROP POLICY IF EXISTS read_logs ON public.logs;
CREATE POLICY read_logs
  ON public.logs
  FOR SELECT
  USING (
    public.can_manage()
    AND (branch_id IS NULL OR public.is_branch_member(branch_id))
  );

ALTER TABLE public.branches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branch_memberships ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS read_branches ON public.branches;
CREATE POLICY read_branches
  ON public.branches
  FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS read_own_branch_memberships ON public.branch_memberships;
CREATE POLICY read_own_branch_memberships
  ON public.branch_memberships
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

GRANT SELECT ON public.branches TO authenticated;
GRANT SELECT ON public.branch_memberships TO authenticated;


-- =============================================================================
-- STEP 8: PROFILES RLS HARDENING (audit finding H1 — privilege escalation)
-- =============================================================================
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified.
--
-- Root cause: a table-level UPDATE grant to `authenticated` plus a policy whose
-- WITH CHECK only verified `id = auth.uid()` (never the `role` column) let any
-- logged-in user run  UPDATE profiles SET role='admin' WHERE id = auth.uid().
--
-- STEP 5 above creates the vulnerable profiles policy; STEP 7 rewrote every
-- other table's RLS but never revisited profiles, so this block closes the hole
-- so any rebuilt/staging environment is born secure.

-- Remove self-service write access. The app only ever SELECTs from profiles,
-- so revoking UPDATE breaks nothing. Role changes happen via the Supabase
-- dashboard / service_role (which bypass this), or a SECURITY DEFINER admin fn.
REVOKE UPDATE ON public.profiles FROM authenticated, anon;

-- Belt-and-suspenders: even if an UPDATE grant is ever re-added, the policy
-- itself forbids a user changing their own role (pins it to the stored value).
DROP POLICY IF EXISTS auth_update_own_profile ON public.profiles;
CREATE POLICY auth_update_own_profile
  ON public.profiles FOR UPDATE
  USING (id = auth.uid())
  WITH CHECK (
    id = auth.uid()
    AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())
  );


-- =============================================================================
-- STEP 9: C1 AGGREGATION & PAGINATION RPCs (audit finding C1 — 1000-row cap)
-- =============================================================================
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified
-- (parity vs the old client-side sums to the dinar + >1000-row cap tests).
--
-- Why: PostgREST caps any raw-row SELECT at 1000 rows. The app used to fetch all
-- transaction rows and sum them in JavaScript, so every total silently
-- under-counted once a branch passed 1000 transactions. These functions move the
-- math into SQL (no such cap) and add server-side pagination for the History
-- list. Also fixes the UTC month-boundary bug (audit H6) by bucketing on the
-- plain `date` column instead of a timestamptz cast.
--
-- ALL functions are SECURITY INVOKER on purpose: they run with the caller's
-- rights so RLS / branch isolation (is_branch_member) still applies — a user can
-- only ever aggregate rows in branches they belong to.
--
-- NOTE: STEP 4 above defines VIEWS also named monthly_summary /
-- current_month_by_category. These RPCs are functions (branch-parameterized) and
-- coexist with those views; the app calls the functions.

-- Supporting index for category/date-scoped aggregations at scale (audit M10).
CREATE INDEX IF NOT EXISTS transactions_branch_category_date_idx
  ON public.transactions (branch_id, category, date);

-- ---- Dashboard (Slice 1) ----

-- Total balance + current-month revenue/expenses, main view, in one call.
CREATE OR REPLACE FUNCTION public.dashboard_stats(p_branch_id uuid)
RETURNS TABLE (total_balance numeric, revenue_this_month numeric, expenses_this_month numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT
    coalesce(sum(amount), 0),
    coalesce(sum(amount)      filter (where amount > 0 and date >= date_trunc('month', current_date)), 0),
    coalesce(sum(abs(amount)) filter (where amount < 0 and date >= date_trunc('month', current_date)), 0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal, false) = false;
$$;

-- Per-month revenue/expense/net, main view (client keeps last 12 for the chart).
CREATE OR REPLACE FUNCTION public.monthly_summary(p_branch_id uuid)
RETURNS TABLE (month date, total_revenue numeric, total_expenses numeric, net numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT
    date_trunc('month', date)::date,
    coalesce(sum(amount) filter (where amount >= 0), 0),
    coalesce(sum(abs(amount)) filter (where amount < 0), 0),
    coalesce(sum(amount), 0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal, false) = false
  GROUP BY date_trunc('month', date)
  ORDER BY 1 ASC;
$$;

-- Current-month expenses grouped by category, main view.
CREATE OR REPLACE FUNCTION public.category_breakdown_current_month(p_branch_id uuid)
RETURNS TABLE (category text, transaction_count bigint, total_amount numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT category, count(*), coalesce(sum(abs(amount)),0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal, false) = false
    AND amount < 0 AND date >= date_trunc('month', current_date)
  GROUP BY category ORDER BY 3 DESC;
$$;

GRANT EXECUTE ON FUNCTION public.dashboard_stats(uuid)                  TO authenticated;
GRANT EXECUTE ON FUNCTION public.monthly_summary(uuid)                  TO authenticated;
GRANT EXECUTE ON FUNCTION public.category_breakdown_current_month(uuid) TO authenticated;

-- ---- Reports (Slice 2) ----

CREATE OR REPLACE FUNCTION public.report_category_expense_totals(p_branch_id uuid, p_start date, p_end date)
RETURNS TABLE (category text, total numeric, count bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT category, coalesce(sum(abs(amount)),0), count(*)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal,false)=false
    AND amount < 0 AND category <> 'Prêts' AND date >= p_start AND date <= p_end
  GROUP BY category ORDER BY 2 DESC;
$$;

CREATE OR REPLACE FUNCTION public.report_salary_totals(p_branch_id uuid, p_start date, p_end date)
RETURNS TABLE (name text, total_paid numeric, count bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT coalesce(e.name,'Inconnu'), coalesce(sum(abs(t.amount)),0), count(*)
  FROM public.transactions t
  LEFT JOIN public.employees e ON e.id = t.employee_id
  WHERE t.branch_id = p_branch_id AND coalesce(t.is_internal,false)=false
    AND t.category = 'Salaires' AND t.employee_id IS NOT NULL
    AND t.date >= p_start AND t.date <= p_end
  GROUP BY coalesce(e.name,'Inconnu') ORDER BY 2 DESC;
$$;

CREATE OR REPLACE FUNCTION public.report_product_totals(p_branch_id uuid, p_start date, p_end date)
RETURNS TABLE (name text, total numeric, count bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT coalesce(p.name,'Inconnu'), coalesce(sum(abs(t.amount)),0), count(*)
  FROM public.transactions t
  LEFT JOIN public.products p ON p.id = t.product_id
  WHERE t.branch_id = p_branch_id AND coalesce(t.is_internal,false)=false
    AND t.category = 'Fournisseurs' AND t.product_id IS NOT NULL
    AND t.date >= p_start AND t.date <= p_end
  GROUP BY coalesce(p.name,'Inconnu') ORDER BY 2 DESC;
$$;

CREATE OR REPLACE FUNCTION public.report_daily_revenue(p_branch_id uuid, p_start date, p_end date)
RETURNS TABLE (date date, amount numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT date, coalesce(sum(amount),0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal,false)=false
    AND amount > 0 AND category <> 'Prêts' AND date >= p_start AND date <= p_end
  GROUP BY date ORDER BY date ASC;
$$;

CREATE OR REPLACE FUNCTION public.report_subcategory_breakdown(p_branch_id uuid, p_start date, p_end date)
RETURNS TABLE (category text, name text, total numeric, count bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT t.category, coalesce(s.name,'Inconnu'), coalesce(sum(abs(t.amount)),0), count(*)
  FROM public.transactions t
  LEFT JOIN public.subcategories s ON s.id = t.subcategory_id
  WHERE t.branch_id = p_branch_id AND coalesce(t.is_internal,false)=false
    AND t.category IN ('Transport','Packaging') AND t.subcategory_id IS NOT NULL
    AND t.amount < 0 AND t.date >= p_start AND t.date <= p_end
  GROUP BY t.category, coalesce(s.name,'Inconnu') ORDER BY t.category, 3 DESC;
$$;

CREATE OR REPLACE FUNCTION public.report_category_pie(p_branch_id uuid, p_start date, p_end date)
RETURNS TABLE (category text, total numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT category, coalesce(sum(abs(amount)),0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal,false)=false
    AND amount < 0 AND category <> 'Prêts' AND date >= p_start AND date <= p_end
  GROUP BY category ORDER BY 2 DESC;
$$;

GRANT EXECUTE ON FUNCTION public.report_category_expense_totals(uuid,date,date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.report_salary_totals(uuid,date,date)           TO authenticated;
GRANT EXECUTE ON FUNCTION public.report_product_totals(uuid,date,date)          TO authenticated;
GRANT EXECUTE ON FUNCTION public.report_daily_revenue(uuid,date,date)           TO authenticated;
GRANT EXECUTE ON FUNCTION public.report_subcategory_breakdown(uuid,date,date)   TO authenticated;
GRANT EXECUTE ON FUNCTION public.report_category_pie(uuid,date,date)            TO authenticated;

-- ---- Categories & Salaries (Slice 3) ----

CREATE OR REPLACE FUNCTION public.category_summary_current_month(p_branch_id uuid)
RETURNS TABLE (category text, count bigint, total numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT category, count(*), coalesce(sum(abs(amount)),0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND coalesce(is_internal,false)=false
    AND date >= date_trunc('month', current_date)
    AND date <  date_trunc('month', current_date) + interval '1 month'
  GROUP BY category;
$$;

CREATE OR REPLACE FUNCTION public.category_period_totals(p_branch_id uuid, p_category text)
RETURNS TABLE (all_time numeric, this_month numeric, last_month numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT
    coalesce(sum(abs(amount)), 0),
    coalesce(sum(abs(amount)) filter (
      where date >= date_trunc('month', current_date)
        and date <  date_trunc('month', current_date) + interval '1 month'), 0),
    coalesce(sum(abs(amount)) filter (
      where date >= date_trunc('month', current_date) - interval '1 month'
        and date <  date_trunc('month', current_date)), 0)
  FROM public.transactions
  WHERE branch_id = p_branch_id AND category = p_category
    AND coalesce(is_internal, false) = false;
$$;

-- Per-employee salary paid for a salary-month (or all-time when p_month is null).
-- Attribution matches getEffectiveSalaryMonth: COALESCE(salary_month, date).
CREATE OR REPLACE FUNCTION public.salary_status(p_branch_id uuid, p_month date DEFAULT NULL)
RETURNS TABLE (employee_id uuid, paid_in_period numeric, payment_count bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT t.employee_id, coalesce(sum(abs(t.amount)),0), count(*)
  FROM public.transactions t
  WHERE t.branch_id = p_branch_id AND t.category = 'Salaires'
    AND coalesce(t.is_internal,false)=false AND t.employee_id IS NOT NULL
    AND (
      p_month IS NULL
      OR date_trunc('month', coalesce(t.salary_month, t.date))::date = date_trunc('month', p_month)::date
    )
  GROUP BY t.employee_id;
$$;

-- Salary paid per employee grouped by effective salary-month (the form loads all
-- months once and looks up the selected one client-side).
CREATE OR REPLACE FUNCTION public.salary_status_by_month(p_branch_id uuid)
RETURNS TABLE (effective_month date, employee_id uuid, paid numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT date_trunc('month', coalesce(t.salary_month, t.date))::date, t.employee_id,
         coalesce(sum(abs(t.amount)),0)
  FROM public.transactions t
  WHERE t.branch_id = p_branch_id AND t.category = 'Salaires'
    AND coalesce(t.is_internal,false)=false AND t.employee_id IS NOT NULL
  GROUP BY 1, 2;
$$;

GRANT EXECUTE ON FUNCTION public.category_summary_current_month(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.category_period_totals(uuid, text)  TO authenticated;
GRANT EXECUTE ON FUNCTION public.salary_status(uuid, date)           TO authenticated;
GRANT EXECUTE ON FUNCTION public.salary_status_by_month(uuid)        TO authenticated;

-- ---- Loan & Investment balances (Slice 4) ----
-- NOTE: these intentionally do NOT filter is_internal (preserves prior behavior;
-- whether internal entries should be excluded is a separate audit decision).

CREATE OR REPLACE FUNCTION public.loan_balances(p_branch_id uuid)
RETURNS TABLE (loan_contact_id uuid, name text, total_lent numeric, total_repaid numeric, remaining numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT t.loan_contact_id, coalesce(lc.name,'Inconnu'),
    coalesce(sum(t.amount) filter (where t.amount > 0), 0),
    coalesce(sum(abs(t.amount)) filter (where t.amount <= 0), 0),
    coalesce(sum(t.amount) filter (where t.amount > 0), 0)
      - coalesce(sum(abs(t.amount)) filter (where t.amount <= 0), 0)
  FROM public.transactions t
  LEFT JOIN public.loan_contacts lc ON lc.id = t.loan_contact_id
  WHERE t.branch_id = p_branch_id AND t.category = 'Prêts' AND t.loan_contact_id IS NOT NULL
  GROUP BY t.loan_contact_id, coalesce(lc.name,'Inconnu');
$$;

CREATE OR REPLACE FUNCTION public.investment_balances(p_branch_id uuid)
RETURNS TABLE (investment_recipient_id uuid, name text, total_invested numeric, total_returned numeric, net_invested numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT t.investment_recipient_id, coalesce(ir.name,'Inconnu'),
    coalesce(sum(abs(t.amount)) filter (where t.amount < 0), 0),
    coalesce(sum(t.amount) filter (where t.amount >= 0), 0),
    coalesce(sum(abs(t.amount)) filter (where t.amount < 0), 0)
      - coalesce(sum(t.amount) filter (where t.amount >= 0), 0)
  FROM public.transactions t
  LEFT JOIN public.investment_recipients ir ON ir.id = t.investment_recipient_id
  WHERE t.branch_id = p_branch_id AND t.category = 'Investissements' AND t.investment_recipient_id IS NOT NULL
  GROUP BY t.investment_recipient_id, coalesce(ir.name,'Inconnu');
$$;

GRANT EXECUTE ON FUNCTION public.loan_balances(uuid)       TO authenticated;
GRANT EXECUTE ON FUNCTION public.investment_balances(uuid) TO authenticated;

-- ---- History pagination (Slice 5) ----
-- transactions_summary (header total+count) and transactions_page (rows) share an
-- identical filter set so header and list always agree. p_search matches
-- description, category, or any joined entity name.

CREATE OR REPLACE FUNCTION public.transactions_summary(
  p_branch_id uuid, p_category text DEFAULT NULL, p_start date DEFAULT NULL,
  p_end date DEFAULT NULL, p_include_internal boolean DEFAULT false,
  p_type text DEFAULT NULL, p_search text DEFAULT NULL)
RETURNS TABLE (total numeric, count bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT coalesce(sum(t.amount), 0), count(*)
  FROM public.transactions t
  LEFT JOIN public.employees e             ON e.id  = t.employee_id
  LEFT JOIN public.fixed_charges fc        ON fc.id = t.fixed_charge_id
  LEFT JOIN public.products p              ON p.id  = t.product_id
  LEFT JOIN public.subcategories s         ON s.id  = t.subcategory_id
  LEFT JOIN public.subscriptions sub       ON sub.id = t.subscription_id
  LEFT JOIN public.loan_contacts lc        ON lc.id = t.loan_contact_id
  LEFT JOIN public.investment_recipients ir ON ir.id = t.investment_recipient_id
  WHERE t.branch_id = p_branch_id
    AND (p_include_internal OR coalesce(t.is_internal, false) = false)
    AND (p_category IS NULL OR t.category = p_category)
    AND (p_start IS NULL OR t.date >= p_start)
    AND (p_end   IS NULL OR t.date <= p_end)
    AND (p_type IS NULL
      OR (p_type = 'expense' AND t.amount < 0)
      OR (p_type = 'revenue' AND t.amount > 0)
      OR (p_type NOT IN ('expense','revenue')))
    AND (p_search IS NULL OR p_search = ''
      OR t.description ilike '%'||p_search||'%' OR t.category ilike '%'||p_search||'%'
      OR e.name ilike '%'||p_search||'%'  OR fc.name ilike '%'||p_search||'%'
      OR p.name ilike '%'||p_search||'%'  OR s.name  ilike '%'||p_search||'%'
      OR sub.name ilike '%'||p_search||'%' OR lc.name ilike '%'||p_search||'%'
      OR ir.name ilike '%'||p_search||'%');
$$;

CREATE OR REPLACE FUNCTION public.transactions_page(
  p_branch_id uuid, p_category text DEFAULT NULL, p_start date DEFAULT NULL,
  p_end date DEFAULT NULL, p_include_internal boolean DEFAULT false,
  p_type text DEFAULT NULL, p_search text DEFAULT NULL,
  p_limit int DEFAULT 50, p_offset int DEFAULT 0)
RETURNS SETOF jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT to_jsonb(t) || jsonb_build_object(
           'entity_name',
           coalesce(e.name, fc.name, p.name, s.name, sub.name, lc.name, ir.name))
  FROM public.transactions t
  LEFT JOIN public.employees e             ON e.id  = t.employee_id
  LEFT JOIN public.fixed_charges fc        ON fc.id = t.fixed_charge_id
  LEFT JOIN public.products p              ON p.id  = t.product_id
  LEFT JOIN public.subcategories s         ON s.id  = t.subcategory_id
  LEFT JOIN public.subscriptions sub       ON sub.id = t.subscription_id
  LEFT JOIN public.loan_contacts lc        ON lc.id = t.loan_contact_id
  LEFT JOIN public.investment_recipients ir ON ir.id = t.investment_recipient_id
  WHERE t.branch_id = p_branch_id
    AND (p_include_internal OR coalesce(t.is_internal, false) = false)
    AND (p_category IS NULL OR t.category = p_category)
    AND (p_start IS NULL OR t.date >= p_start)
    AND (p_end   IS NULL OR t.date <= p_end)
    AND (p_type IS NULL
      OR (p_type = 'expense' AND t.amount < 0)
      OR (p_type = 'revenue' AND t.amount > 0)
      OR (p_type NOT IN ('expense','revenue')))
    AND (p_search IS NULL OR p_search = ''
      OR t.description ilike '%'||p_search||'%' OR t.category ilike '%'||p_search||'%'
      OR e.name ilike '%'||p_search||'%'  OR fc.name ilike '%'||p_search||'%'
      OR p.name ilike '%'||p_search||'%'  OR s.name  ilike '%'||p_search||'%'
      OR sub.name ilike '%'||p_search||'%' OR lc.name ilike '%'||p_search||'%'
      OR ir.name ilike '%'||p_search||'%')
  ORDER BY t.date DESC, t.created_at DESC
  LIMIT greatest(p_limit, 0) OFFSET greatest(p_offset, 0);
$$;

GRANT EXECUTE ON FUNCTION public.transactions_summary(uuid,text,date,date,boolean,text,text)     TO authenticated;
GRANT EXECUTE ON FUNCTION public.transactions_page(uuid,text,date,date,boolean,text,text,int,int) TO authenticated;


-- =============================================================================
-- DONE
-- After running this script:
-- 1. Go to Supabase Authentication and create your users
--    (profile rows are created automatically with role = 'viewer')
-- 2. Update roles for admin/mod users:
--
--    UPDATE public.profiles SET role = 'admin' WHERE id = '<user-uuid>';
--    UPDATE public.profiles SET role = 'mod'   WHERE id = '<user-uuid>';
--
-- The UUID for each user can be found in Supabase → Authentication → Users
-- =============================================================================
