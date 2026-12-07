-- ============================================================================
-- RENTDESK - PER-ACCOUNT DATABASE ISOLATION & 3-ROLE SWITCHING MIGRATION
-- Target: Supabase (PostgreSQL 15+)
-- Implements:
--   1. Multi-tenant per-account isolation via `owner_id = auth.uid()` on all tables
--   2. Per-owner composite UNIQUE constraints (plate_number, vin, nik, tx_code)
--   3. Each account can switch between all 3 roles (FRONT_DESK, MECHANIC, MANAGER)
--      via `set_my_active_role()` while RLS enforces both tenant & role boundaries
-- ============================================================================

-- 1. ADD OWNER_ID COLUMNS & INDEXES FOR PER-ACCOUNT ISOLATION
ALTER TABLE vehicles
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE customers
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE rentals
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE inspections
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE maintenance_rules
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE maintenance_logs
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE audit_logs
    ADD COLUMN IF NOT EXISTS owner_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE;

CREATE INDEX IF NOT EXISTS idx_vehicles_owner ON vehicles(owner_id);
CREATE INDEX IF NOT EXISTS idx_customers_owner ON customers(owner_id);
CREATE INDEX IF NOT EXISTS idx_rentals_owner ON rentals(owner_id);
CREATE INDEX IF NOT EXISTS idx_inspections_owner ON inspections(owner_id);
CREATE INDEX IF NOT EXISTS idx_maint_rules_owner ON maintenance_rules(owner_id);
CREATE INDEX IF NOT EXISTS idx_maint_logs_owner ON maintenance_logs(owner_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_owner ON audit_logs(owner_id);

-- 2. REPLACE GLOBAL UNIQUE CONSTRAINTS WITH PER-OWNER UNIQUE CONSTRAINTS
-- Allows each account's isolated database to hold its own fleet plates, NIKs, and codes.
ALTER TABLE vehicles DROP CONSTRAINT IF EXISTS vehicles_plate_number_key;
ALTER TABLE vehicles DROP CONSTRAINT IF EXISTS vehicles_vin_key;
ALTER TABLE customers DROP CONSTRAINT IF EXISTS customers_nik_key;
ALTER TABLE rentals DROP CONSTRAINT IF EXISTS rentals_transaction_code_key;

CREATE UNIQUE INDEX IF NOT EXISTS uq_vehicles_owner_plate ON vehicles(owner_id, plate_number);
CREATE UNIQUE INDEX IF NOT EXISTS uq_vehicles_owner_vin ON vehicles(owner_id, vin);
CREATE UNIQUE INDEX IF NOT EXISTS uq_customers_owner_nik ON customers(owner_id, nik);
CREATE UNIQUE INDEX IF NOT EXISTS uq_rentals_owner_tx ON rentals(owner_id, transaction_code);

-- 3. AUTO-STAMP & LOCK OWNER_ID ON INSERT/UPDATE
CREATE OR REPLACE FUNCTION trigger_enforce_owner_id()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.owner_id := COALESCE(NEW.owner_id, auth.uid());
    ELSIF TG_OP = 'UPDATE' THEN
        NEW.owner_id := OLD.owner_id;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_vehicles_owner ON vehicles;
CREATE TRIGGER trg_vehicles_owner BEFORE INSERT OR UPDATE ON vehicles
FOR EACH ROW EXECUTE FUNCTION trigger_enforce_owner_id();

DROP TRIGGER IF EXISTS trg_customers_owner ON customers;
CREATE TRIGGER trg_customers_owner BEFORE INSERT OR UPDATE ON customers
FOR EACH ROW EXECUTE FUNCTION trigger_enforce_owner_id();

DROP TRIGGER IF EXISTS trg_rentals_owner ON rentals;
CREATE TRIGGER trg_rentals_owner BEFORE INSERT OR UPDATE ON rentals
FOR EACH ROW EXECUTE FUNCTION trigger_enforce_owner_id();

DROP TRIGGER IF EXISTS trg_inspections_owner ON inspections;
CREATE TRIGGER trg_inspections_owner BEFORE INSERT OR UPDATE ON inspections
FOR EACH ROW EXECUTE FUNCTION trigger_enforce_owner_id();

DROP TRIGGER IF EXISTS trg_maint_rules_owner ON maintenance_rules;
CREATE TRIGGER trg_maint_rules_owner BEFORE INSERT OR UPDATE ON maintenance_rules
FOR EACH ROW EXECUTE FUNCTION trigger_enforce_owner_id();

DROP TRIGGER IF EXISTS trg_maint_logs_owner ON maintenance_logs;
CREATE TRIGGER trg_maint_logs_owner BEFORE INSERT OR UPDATE ON maintenance_logs
FOR EACH ROW EXECUTE FUNCTION trigger_enforce_owner_id();

-- 4. ALLOW EACH ACCOUNT TO SWITCH BETWEEN ALL 3 ROLES WITHIN ITS OWN PROFILE
CREATE OR REPLACE FUNCTION set_my_active_role(p_role user_role)
RETURNS user_role
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Autentikasi diperlukan untuk mengganti peran aktif.';
    END IF;

    UPDATE profiles
    SET role = p_role,
        updated_at = NOW()
    WHERE id = auth.uid();

    IF NOT FOUND THEN
        INSERT INTO profiles (id, full_name, role)
        VALUES (auth.uid(), 'Petugas RentDesk', p_role)
        ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role, updated_at = NOW();
    END IF;

    RETURN p_role;
END;
$$;

-- 5. SCOPE RETENTION & ANONYMIZATION FUNCTIONS TO CALLER'S OWN ACCOUNT
CREATE OR REPLACE FUNCTION anonymize_customer_pii(p_customer_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_has_active_rental BOOLEAN;
BEGIN
    IF current_app_role() != 'MANAGER' THEN
        RAISE EXCEPTION 'Hanya peran MANAGER yang berwenang menganonimkan PII pelanggan.';
    END IF;

    SELECT EXISTS(
        SELECT 1 FROM rentals
        WHERE customer_id = p_customer_id
          AND owner_id = auth.uid()
          AND rental_status IN ('BOOKED', 'ACTIVE')
    ) INTO v_has_active_rental;

    IF v_has_active_rental THEN
        RAISE EXCEPTION 'Tidak dapat menganonimkan PII pelanggan yang masih memiliki sewa BOOKED/ACTIVE.';
    END IF;

    UPDATE customers
    SET
        nik = 'ANON-' || SUBSTRING(id::TEXT, 1, 8),
        sim_number = 'REDACTED',
        nik_encrypted = NULL,
        sim_number_encrypted = NULL,
        full_name = 'Pelanggan Teranonimisasi',
        phone_number = 'REDACTED',
        email = NULL,
        address = NULL,
        ktp_photo_url = NULL,
        sim_photo_url = NULL,
        is_pii_anonymized = TRUE,
        pii_anonymized_at = NOW(),
        updated_at = NOW()
    WHERE id = p_customer_id
      AND owner_id = auth.uid()
      AND is_pii_anonymized = FALSE;

    IF FOUND THEN
        INSERT INTO audit_logs (owner_id, table_name, record_id, action, performed_by, new_data)
        VALUES (
            auth.uid(),
            'customers',
            p_customer_id,
            'PII_ANONYMIZE',
            auth.uid(),
            jsonb_build_object('reason', 'Data retention / right-to-erasure compliance', 'anonymized_at', NOW())
        );
        RETURN TRUE;
    END IF;

    RETURN FALSE;
END;
$$;

CREATE OR REPLACE FUNCTION purge_expired_customer_pii()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_rec RECORD;
    v_purged_count INTEGER := 0;
BEGIN
    IF current_app_role() != 'MANAGER' THEN
        RAISE EXCEPTION 'Hanya peran MANAGER yang berwenang menjalankan retensi PII.';
    END IF;

    FOR v_rec IN
        SELECT c.id
        FROM customers c
        WHERE c.owner_id = auth.uid()
          AND c.is_pii_anonymized = FALSE
          AND c.retention_expires_at <= NOW()
          AND NOT EXISTS (
              SELECT 1 FROM rentals r
              WHERE r.customer_id = c.id
                AND r.owner_id = auth.uid()
                AND r.rental_status IN ('BOOKED', 'ACTIVE')
          )
    LOOP
        IF anonymize_customer_pii(v_rec.id) THEN
            v_purged_count := v_purged_count + 1;
        END IF;
    END LOOP;

    RETURN v_purged_count;
END;
$$;

-- 6. PER-ACCOUNT + ROLE-BASED ROW-LEVEL SECURITY (RLS) POLICIES
-- Drop previous policies (both the PII-era names and this migration's own
-- names) so re-running the migration is idempotent.
DROP POLICY IF EXISTS "Vehicles: authenticated read" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: role-based update" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: manager insert delete" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: manager delete" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: owner select" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: owner insert" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: owner update" ON vehicles;
DROP POLICY IF EXISTS "Vehicles: owner manager delete" ON vehicles;

DROP POLICY IF EXISTS "Customers PII: front_desk & manager select" ON customers;
DROP POLICY IF EXISTS "Customers PII: front_desk & manager insert" ON customers;
DROP POLICY IF EXISTS "Customers PII: front_desk & manager update" ON customers;
DROP POLICY IF EXISTS "Customers PII: manager delete only" ON customers;
DROP POLICY IF EXISTS "Customers PII: owner front_desk & manager select" ON customers;
DROP POLICY IF EXISTS "Customers PII: owner front_desk & manager insert" ON customers;
DROP POLICY IF EXISTS "Customers PII: owner front_desk & manager update" ON customers;
DROP POLICY IF EXISTS "Customers PII: owner manager delete" ON customers;

DROP POLICY IF EXISTS "Rentals: authenticated select" ON rentals;
DROP POLICY IF EXISTS "Rentals: front_desk & manager write" ON rentals;
DROP POLICY IF EXISTS "Rentals: front_desk & manager update" ON rentals;
DROP POLICY IF EXISTS "Rentals: owner select" ON rentals;
DROP POLICY IF EXISTS "Rentals: owner front_desk & manager insert" ON rentals;
DROP POLICY IF EXISTS "Rentals: owner front_desk & manager update" ON rentals;

DROP POLICY IF EXISTS "Inspections: authenticated select" ON inspections;
DROP POLICY IF EXISTS "Inspections: staff insert" ON inspections;
DROP POLICY IF EXISTS "Inspections: owner select" ON inspections;
DROP POLICY IF EXISTS "Inspections: owner insert" ON inspections;

DROP POLICY IF EXISTS "Maintenance rules: authenticated select" ON maintenance_rules;
DROP POLICY IF EXISTS "Maintenance rules: mechanic & manager manage" ON maintenance_rules;
DROP POLICY IF EXISTS "Maintenance rules: owner select" ON maintenance_rules;
DROP POLICY IF EXISTS "Maintenance rules: owner insert" ON maintenance_rules;
DROP POLICY IF EXISTS "Maintenance rules: owner mechanic & manager update" ON maintenance_rules;
DROP POLICY IF EXISTS "Maintenance logs: authenticated select" ON maintenance_logs;
DROP POLICY IF EXISTS "Maintenance logs: mechanic & manager manage" ON maintenance_logs;
DROP POLICY IF EXISTS "Maintenance logs: owner select" ON maintenance_logs;
DROP POLICY IF EXISTS "Maintenance logs: owner mechanic & manager manage" ON maintenance_logs;

DROP POLICY IF EXISTS "Audit logs: manager read only" ON audit_logs;
DROP POLICY IF EXISTS "Audit logs: owner manager select" ON audit_logs;

-- Vehicles: isolated to owner_id = auth.uid()
CREATE POLICY "Vehicles: owner select"
    ON vehicles FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Vehicles: owner insert"
    ON vehicles FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Vehicles: owner update"
    ON vehicles FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Vehicles: owner manager delete"
    ON vehicles FOR DELETE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

-- Customers (SENSITIVE PII): isolated to owner_id = auth.uid() AND blocked when active role is MECHANIC
CREATE POLICY "Customers PII: owner front_desk & manager select"
    ON customers FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: owner front_desk & manager insert"
    ON customers FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: owner front_desk & manager update"
    ON customers FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: owner manager delete"
    ON customers FOR DELETE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

-- Rentals: isolated to owner_id = auth.uid()
CREATE POLICY "Rentals: owner select"
    ON rentals FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Rentals: owner front_desk & manager insert"
    ON rentals FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Rentals: owner front_desk & manager update"
    ON rentals FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

-- Inspections: isolated to owner_id = auth.uid()
CREATE POLICY "Inspections: owner select"
    ON inspections FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Inspections: owner insert"
    ON inspections FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

-- Maintenance Rules & Logs: isolated to owner_id = auth.uid()
CREATE POLICY "Maintenance rules: owner select"
    ON maintenance_rules FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance rules: owner insert"
    ON maintenance_rules FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance rules: owner mechanic & manager update"
    ON maintenance_rules FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance logs: owner select"
    ON maintenance_logs FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance logs: owner mechanic & manager manage"
    ON maintenance_logs FOR ALL TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'));

-- Audit logs: isolated to owner_id = auth.uid() AND MANAGER role
CREATE POLICY "Audit logs: owner manager select"
    ON audit_logs FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

-- 7. ISOLATE PRIVATE STORAGE (`identity-docs`) PER ACCOUNT FOLDER (`<auth.uid()>/...`)
DROP POLICY IF EXISTS "Identity docs: front_desk & manager read" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: front_desk & manager upload" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: manager delete" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: owner front_desk & manager read" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: owner front_desk & manager upload" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: owner manager delete" ON storage.objects;

CREATE POLICY "Identity docs: owner front_desk & manager read"
    ON storage.objects FOR SELECT TO authenticated
    USING (
        bucket_id = 'identity-docs'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND current_app_role() IN ('FRONT_DESK', 'MANAGER')
    );

CREATE POLICY "Identity docs: owner front_desk & manager upload"
    ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'identity-docs'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND current_app_role() IN ('FRONT_DESK', 'MANAGER')
    );

CREATE POLICY "Identity docs: owner manager delete"
    ON storage.objects FOR DELETE TO authenticated
    USING (
        bucket_id = 'identity-docs'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND current_app_role() = 'MANAGER'
    );
