-- ============================================================================
-- RENTDESK - SECURITY HARDENING & MIGRATION CONSOLIDATION
-- Target: Supabase (PostgreSQL 15+)
--
-- WHY THIS FILE EXISTS
-- The 2026-12-06/07 migrations were written in an order-dependent way:
--   * `20261206_pii_security_rls_retention.sql` sorts last among the original
--     filenames and re-adds permissive policies without `owner_id` guards.
--   * `20261207000000_per_email_isolation.sql` depends on helpers/columns that
--     are only created by the PII migration, so a fresh `supabase db reset`
--     would fail depending on filename ordering.
--
-- This migration sorts AFTER all of them and rebuilds the security surface
-- deterministically, so the final state is the same whether the database was
-- provisioned from scratch or had the conflicting migrations applied earlier.
--
-- Fixes:
--   1. Removes the hard-coded PII encryption passphrase fallback and stores a
--      generated key in the non-exposed `private` schema (GUC/Vault override).
--   2. Revokes EXECUTE on security-definer helpers from anon/public so the
--      passphrase and decrypt helpers are no longer callable through PostgREST.
--   3. Replaces retention/anonymization RPCs with role + owner scoped versions.
--   4. Drops EVERY policy on application tables and storage objects, then
--      recreates only owner-scoped, authenticated-only policies.
--   5. Hardens `owner_id` stamping and makes `customers_masked` obey RLS.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. PRIVATE PII KEY STORAGE (never committed to source control)
-- ----------------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS private;

REVOKE ALL ON SCHEMA private FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON SCHEMA private FROM anon';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'REVOKE ALL ON SCHEMA private FROM authenticated';
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS private.app_secrets (
    name       TEXT PRIMARY KEY,
    secret     TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

REVOKE ALL ON TABLE private.app_secrets FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON TABLE private.app_secrets FROM anon';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'REVOKE ALL ON TABLE private.app_secrets FROM authenticated';
    END IF;
END $$;

-- Generate a strong random key once. Operators can override it with:
--   ALTER DATABASE postgres SET "app.settings.pii_encryption_key" = '<key>';
INSERT INTO private.app_secrets (name, secret)
SELECT 'pii_encryption_key', encode(gen_random_bytes(32), 'base64')
WHERE NOT EXISTS (
    SELECT 1 FROM private.app_secrets WHERE name = 'pii_encryption_key'
);

CREATE OR REPLACE FUNCTION private.rentdesk_pii_secret()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT COALESCE(
        NULLIF(current_setting('app.settings.pii_encryption_key', TRUE), ''),
        (SELECT secret FROM private.app_secrets WHERE name = 'pii_encryption_key')
    );
$$;

REVOKE ALL ON FUNCTION private.rentdesk_pii_secret() FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION private.rentdesk_pii_secret() FROM anon';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION private.rentdesk_pii_secret() FROM authenticated';
    END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 2. AES-256 HELPERS NOW READ THE KEY FROM PRIVATE STORAGE
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.encrypt_sensitive_id(p_plain TEXT)
RETURNS BYTEA
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    IF p_plain IS NULL OR LENGTH(TRIM(p_plain)) = 0 THEN
        RETURN NULL;
    END IF;
    RETURN pgp_sym_encrypt(
        p_plain,
        private.rentdesk_pii_secret(),
        'cipher-algo=aes256, compress-algo=1'
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.decrypt_sensitive_id(p_cipher BYTEA)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_role user_role;
BEGIN
    v_role := current_app_role();
    IF v_role IS NULL OR v_role NOT IN ('FRONT_DESK', 'MANAGER') THEN
        RAISE EXCEPTION 'Akses ditolak: peran % tidak berwenang mendekripsi dokumen identitas.', v_role;
    END IF;
    IF p_cipher IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN pgp_sym_decrypt(p_cipher, private.rentdesk_pii_secret());
END;
$$;

-- The old passphrase helper was a hard-coded secret and was exposed through
-- PostgREST RPC because "public" functions are executable by PUBLIC by default.
DROP FUNCTION IF EXISTS public.rentdesk_pii_secret();

-- Re-encrypt existing rows with the generated key so stale ciphertext created
-- with the old committed fallback key remains readable.
UPDATE public.customers
SET
    nik_encrypted = public.encrypt_sensitive_id(nik),
    sim_number_encrypted = public.encrypt_sensitive_id(sim_number),
    nik_hash = COALESCE(NULLIF(nik_hash, ''), encode(digest(nik, 'sha256'), 'hex'))
WHERE is_pii_anonymized = FALSE
  AND nik IS NOT NULL
  AND nik <> 'REDACTED'
  AND nik NOT LIKE '%•%';

-- ----------------------------------------------------------------------------
-- 3. RETENTION / ANONYMIZATION: ROLE + OWNER SCOPED
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.anonymize_customer_pii(p_customer_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_has_active_rental BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR current_app_role() IS DISTINCT FROM 'MANAGER' THEN
        RAISE EXCEPTION 'Hanya peran MANAGER pada akun ini yang berwenang menganonimkan PII pelanggan.';
    END IF;

    SELECT EXISTS(
        SELECT 1 FROM public.rentals
        WHERE customer_id = p_customer_id
          AND owner_id = auth.uid()
          AND rental_status IN ('BOOKED', 'ACTIVE')
    ) INTO v_has_active_rental;

    IF v_has_active_rental THEN
        RAISE EXCEPTION 'Tidak dapat menganonimkan PII pelanggan yang masih memiliki sewa BOOKED/ACTIVE.';
    END IF;

    UPDATE public.customers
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
        INSERT INTO public.audit_logs (owner_id, table_name, record_id, action, performed_by, new_data)
        VALUES (
            auth.uid(),
            'customers',
            p_customer_id,
            'PII_ANONYMIZE',
            auth.uid(),
            jsonb_build_object(
                'reason', 'Data retention / right-to-erasure compliance',
                'anonymized_at', NOW()
            )
        );
        RETURN TRUE;
    END IF;

    RETURN FALSE;
END;
$$;

CREATE OR REPLACE FUNCTION public.purge_expired_customer_pii()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_rec RECORD;
    v_purged_count INTEGER := 0;
BEGIN
    IF auth.uid() IS NULL OR current_app_role() IS DISTINCT FROM 'MANAGER' THEN
        RAISE EXCEPTION 'Hanya peran MANAGER pada akun ini yang berwenang menjalankan retensi PII.';
    END IF;

    FOR v_rec IN
        SELECT c.id
        FROM public.customers c
        WHERE c.owner_id = auth.uid()
          AND c.is_pii_anonymized = FALSE
          AND c.retention_expires_at <= NOW()
          AND NOT EXISTS (
              SELECT 1 FROM public.rentals r
              WHERE r.customer_id = c.id
                AND r.owner_id = auth.uid()
                AND r.rental_status IN ('BOOKED', 'ACTIVE')
          )
    LOOP
        IF public.anonymize_customer_pii(v_rec.id) THEN
            v_purged_count := v_purged_count + 1;
        END IF;
    END LOOP;

    RETURN v_purged_count;
END;
$$;

-- ----------------------------------------------------------------------------
-- 4. OWNER-SCOPED AVAILABILITY / HEALTH HELPERS
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.check_vehicle_availability(
    p_vehicle_id UUID,
    p_start_time TIMESTAMPTZ,
    p_end_time TIMESTAMPTZ,
    p_exclude_rental_id UUID DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    conflict_count INTEGER;
    v_status vehicle_status;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN FALSE;
    END IF;

    SELECT status INTO v_status
    FROM public.vehicles
    WHERE id = p_vehicle_id AND owner_id = auth.uid();

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF v_status IN ('TIDAK_AKTIF', 'PERAWATAN') THEN
        RETURN FALSE;
    END IF;

    SELECT COUNT(*) INTO conflict_count
    FROM public.rentals
    WHERE vehicle_id = p_vehicle_id
      AND owner_id = auth.uid()
      AND rental_status IN ('BOOKED', 'ACTIVE')
      AND (p_exclude_rental_id IS NULL OR id <> p_exclude_rental_id)
      AND (p_start_time < planned_end_time) AND (p_end_time > start_time);

    IF conflict_count > 0 THEN
        RETURN FALSE;
    END IF;

    SELECT COUNT(*) INTO conflict_count
    FROM public.maintenance_logs
    WHERE vehicle_id = p_vehicle_id
      AND owner_id = auth.uid()
      AND status IN ('SCHEDULED', 'IN_PROGRESS')
      AND (
          (p_start_time::DATE <= COALESCE(completed_date, entry_date + INTERVAL '3 days'))
          AND (p_end_time::DATE >= entry_date)
      );

    IF conflict_count > 0 THEN
        RETURN FALSE;
    END IF;

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_vehicle_health(p_vehicle_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    r RECORD;
    v_odo INTEGER;
    v_health health_level := 'HIJAU';
    km_diff INTEGER;
    days_diff INTEGER;
    urgencies JSONB := '[]'::jsonb;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN jsonb_build_object('vehicle_id', p_vehicle_id, 'overall_health', 'HIJAU', 'alerts', urgencies);
    END IF;

    SELECT odometer_current INTO v_odo
    FROM public.vehicles
    WHERE id = p_vehicle_id AND owner_id = auth.uid();

    IF NOT FOUND THEN
        RETURN jsonb_build_object('vehicle_id', p_vehicle_id, 'overall_health', 'HIJAU', 'alerts', urgencies);
    END IF;

    FOR r IN
        SELECT * FROM public.maintenance_rules
        WHERE vehicle_id = p_vehicle_id AND owner_id = auth.uid()
    LOOP
        km_diff := NULL;
        days_diff := NULL;

        IF r.interval_km IS NOT NULL THEN
            km_diff := (r.last_service_km + r.interval_km) - v_odo;
        END IF;

        IF r.interval_days IS NOT NULL THEN
            days_diff := (r.last_service_date + (r.interval_days || ' days')::INTERVAL)::DATE - CURRENT_DATE;
        END IF;

        IF (km_diff IS NOT NULL AND km_diff <= 0) OR (days_diff IS NOT NULL AND days_diff <= 0) THEN
            v_health := 'MERAH';
            urgencies := urgencies || jsonb_build_object(
                'service_type', r.service_type,
                'status', 'MERAH',
                'km_remaining', km_diff,
                'days_remaining', days_diff
            );
        ELSIF (km_diff IS NOT NULL AND km_diff <= 500) OR (days_diff IS NOT NULL AND days_diff <= 7) THEN
            IF v_health <> 'MERAH' THEN
                v_health := 'KUNING';
            END IF;
            urgencies := urgencies || jsonb_build_object(
                'service_type', r.service_type,
                'status', 'KUNING',
                'km_remaining', km_diff,
                'days_remaining', days_diff
            );
        END IF;
    END LOOP;

    RETURN jsonb_build_object(
        'vehicle_id', p_vehicle_id,
        'overall_health', v_health,
        'alerts', urgencies
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 5. FUNCTION EXECUTE GRANTS (PostgREST exposes executable public functions)
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.encrypt_sensitive_id(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.decrypt_sensitive_id(BYTEA) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.current_app_role() FROM PUBLIC;
DO $$
BEGIN
    -- Guarded: Step 2A may have dropped this function before this file is re-run.
    IF to_regprocedure('public.set_my_active_role(user_role)') IS NOT NULL THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.set_my_active_role(user_role) FROM PUBLIC';
    END IF;
END $$;
REVOKE ALL ON FUNCTION public.anonymize_customer_pii(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.purge_expired_customer_pii() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.check_vehicle_availability(UUID, TIMESTAMPTZ, TIMESTAMPTZ, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_vehicle_health(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.mask_identity_number(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.handle_new_auth_user_profile() FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        REVOKE ALL ON FUNCTION public.current_app_role() FROM anon;
        IF to_regprocedure('public.set_my_active_role(user_role)') IS NOT NULL THEN
            EXECUTE 'REVOKE ALL ON FUNCTION public.set_my_active_role(user_role) FROM anon';
        END IF;
        REVOKE ALL ON FUNCTION public.anonymize_customer_pii(UUID) FROM anon;
        REVOKE ALL ON FUNCTION public.purge_expired_customer_pii() FROM anon;
        REVOKE ALL ON FUNCTION public.check_vehicle_availability(UUID, TIMESTAMPTZ, TIMESTAMPTZ, UUID) FROM anon;
        REVOKE ALL ON FUNCTION public.get_vehicle_health(UUID) FROM anon;
        REVOKE ALL ON FUNCTION public.mask_identity_number(TEXT) FROM anon;
        REVOKE ALL ON FUNCTION public.handle_new_auth_user_profile() FROM anon;
    END IF;
END $$;

GRANT EXECUTE ON FUNCTION public.current_app_role() TO authenticated, service_role;
DO $$
BEGIN
    IF to_regprocedure('public.set_my_active_role(user_role)') IS NOT NULL THEN
        EXECUTE 'GRANT EXECUTE ON FUNCTION public.set_my_active_role(user_role) TO authenticated, service_role';
    END IF;
END $$;
GRANT EXECUTE ON FUNCTION public.anonymize_customer_pii(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purge_expired_customer_pii() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.check_vehicle_availability(UUID, TIMESTAMPTZ, TIMESTAMPTZ, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_vehicle_health(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mask_identity_number(TEXT) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 6. HARDEN OWNER_ID STAMPING (client-supplied owner_id is ignored)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.trigger_enforce_owner_id()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        -- Prefer the authenticated identity over any client-supplied value.
        NEW.owner_id := COALESCE(auth.uid(), NEW.owner_id);
        IF NEW.owner_id IS NULL THEN
            RAISE EXCEPTION 'owner_id tidak dapat ditentukan untuk operasi ini.';
        END IF;
    ELSIF TG_OP = 'UPDATE' THEN
        NEW.owner_id := OLD.owner_id;
    END IF;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trigger_enforce_owner_id() FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        REVOKE ALL ON FUNCTION public.trigger_enforce_owner_id() FROM anon;
    END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 7. REBUILD ALL APPLICATION POLICIES FROM SCRATCH
-- ----------------------------------------------------------------------------
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN
        SELECT schemaname, tablename, policyname
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename IN (
              'profiles', 'vehicles', 'customers', 'rentals',
              'inspections', 'maintenance_rules', 'maintenance_logs', 'audit_logs'
          )
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
    END LOOP;
END $$;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rentals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspections ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.maintenance_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.maintenance_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

-- Profiles: own row only; MANAGER may read/manage, but role changes are still
-- self-service and must be replaced with server-assigned roles (next step).
CREATE POLICY "Profiles: self select"
    ON public.profiles FOR SELECT TO authenticated
    USING (id = auth.uid() OR current_app_role() = 'MANAGER');

CREATE POLICY "Profiles: self insert"
    ON public.profiles FOR INSERT TO authenticated
    WITH CHECK (id = auth.uid());

CREATE POLICY "Profiles: self update"
    ON public.profiles FOR UPDATE TO authenticated
    USING (id = auth.uid() OR current_app_role() = 'MANAGER')
    WITH CHECK (id = auth.uid() OR current_app_role() = 'MANAGER');

CREATE POLICY "Profiles: manager delete"
    ON public.profiles FOR DELETE TO authenticated
    USING (current_app_role() = 'MANAGER');

-- Vehicles: isolated per owner; only MANAGER may register/delete units.
CREATE POLICY "Vehicles: owner select"
    ON public.vehicles FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Vehicles: owner manager insert"
    ON public.vehicles FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

CREATE POLICY "Vehicles: owner update"
    ON public.vehicles FOR UPDATE TO authenticated
    USING (owner_id = auth.uid())
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Vehicles: owner manager delete"
    ON public.vehicles FOR DELETE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

-- Customers (PII): owner-scoped and blocked for MECHANIC.
CREATE POLICY "Customers PII: owner front_desk & manager select"
    ON public.customers FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: owner front_desk & manager insert"
    ON public.customers FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: owner front_desk & manager update"
    ON public.customers FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: owner manager delete"
    ON public.customers FOR DELETE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

-- Rentals: all roles may read, FRONT_DESK/MANAGER may write, isolated per owner.
CREATE POLICY "Rentals: owner select"
    ON public.rentals FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Rentals: owner front_desk & manager insert"
    ON public.rentals FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Rentals: owner front_desk & manager update"
    ON public.rentals FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

-- Inspections: owner-scoped, all roles may read/insert.
CREATE POLICY "Inspections: owner select"
    ON public.inspections FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Inspections: owner insert"
    ON public.inspections FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid());

-- Maintenance rules: all roles read; MECHANIC/MANAGER may write.
CREATE POLICY "Maintenance rules: owner select"
    ON public.maintenance_rules FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Maintenance rules: owner insert"
    ON public.maintenance_rules FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance rules: owner mechanic & manager update"
    ON public.maintenance_rules FOR UPDATE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance rules: owner mechanic & manager delete"
    ON public.maintenance_rules FOR DELETE TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'));

-- Maintenance logs: all roles read; MECHANIC/MANAGER manage.
CREATE POLICY "Maintenance logs: owner select"
    ON public.maintenance_logs FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Maintenance logs: owner mechanic & manager manage"
    ON public.maintenance_logs FOR ALL TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'))
    WITH CHECK (owner_id = auth.uid() AND current_app_role() IN ('MECHANIC', 'MANAGER'));

-- Audit logs: owner + MANAGER read-only (writes happen through definer RPCs).
CREATE POLICY "Audit logs: owner manager select"
    ON public.audit_logs FOR SELECT TO authenticated
    USING (owner_id = auth.uid() AND current_app_role() = 'MANAGER');

-- ----------------------------------------------------------------------------
-- 8. PRIVATE STORAGE BUCKET POLICIES (folder = <auth.uid()>/...)
-- ----------------------------------------------------------------------------
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN
        SELECT policyname
        FROM pg_policies
        WHERE schemaname = 'storage'
          AND tablename = 'objects'
          AND (
              COALESCE(qual, '') ILIKE '%identity-docs%'
              OR COALESCE(with_check, '') ILIKE '%identity-docs%'
          )
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON storage.objects', r.policyname);
    END LOOP;
END $$;

UPDATE storage.buckets SET public = FALSE WHERE id = 'identity-docs';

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

-- ----------------------------------------------------------------------------
-- 9. VIEWS MUST OBEY CALLER RLS
-- ----------------------------------------------------------------------------
DO $$
BEGIN
    IF to_regclass('public.customers_masked') IS NOT NULL THEN
        EXECUTE 'ALTER VIEW public.customers_masked SET (security_invoker = true)';
        EXECUTE 'GRANT SELECT ON public.customers_masked TO authenticated';
    END IF;
END $$;
