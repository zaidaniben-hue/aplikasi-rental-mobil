-- ============================================================================
-- RENTDESK - PII SECURITY, ROLE-BASED RLS, & DATA RETENTION POLICY MIGRATION
-- Target: Supabase (PostgreSQL 15+)
-- Implements:
--   1. AES-256 Encrypted Storage for NIK/KTP/SIM (pgcrypto) & Private Storage Bucket
--   2. Strict Role-Based Row-Level Security (FRONT_DESK, MECHANIC, MANAGER)
--   3. Automated Data Retention & Anonymization Policy (UU PDP Compliance)
-- ============================================================================

-- 1. ENABLE CRYPTOGRAPHIC EXTENSION
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 2. ADD ENCRYPTED PII & RETENTION METADATA COLUMNS ON CUSTOMERS
ALTER TABLE customers
    ADD COLUMN IF NOT EXISTS nik_encrypted BYTEA,
    ADD COLUMN IF NOT EXISTS sim_number_encrypted BYTEA,
    ADD COLUMN IF NOT EXISTS nik_hash TEXT,
    ADD COLUMN IF NOT EXISTS pii_consent_at TIMESTAMPTZ DEFAULT NOW(),
    ADD COLUMN IF NOT EXISTS retention_expires_at TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '365 days'),
    ADD COLUMN IF NOT EXISTS pii_anonymized_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS is_pii_anonymized BOOLEAN NOT NULL DEFAULT FALSE;

CREATE INDEX IF NOT EXISTS idx_customers_nik_hash ON customers(nik_hash);
CREATE INDEX IF NOT EXISTS idx_customers_retention_expires ON customers(retention_expires_at)
    WHERE is_pii_anonymized = FALSE;

-- 3. HELPER FUNCTIONS: ROLE RESOLUTION, MASKING, AND AES-256 ENCRYPTION
CREATE OR REPLACE FUNCTION current_app_role()
RETURNS user_role
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT role FROM profiles WHERE id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION mask_identity_number(p_value TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_len INTEGER;
BEGIN
    IF p_value IS NULL OR LENGTH(TRIM(p_value)) = 0 THEN
        RETURN '';
    END IF;
    v_len := LENGTH(p_value);
    IF v_len <= 4 THEN
        RETURN REPEAT('•', v_len);
    ELSIF v_len <= 8 THEN
        RETURN LEFT(p_value, 2) || REPEAT('•', v_len - 4) || RIGHT(p_value, 2);
    ELSE
        RETURN LEFT(p_value, 4) || REPEAT('•', v_len - 8) || RIGHT(p_value, 4);
    END IF;
END;
$$;

-- Private key storage: never commit a fallback passphrase to source control.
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

-- Resolve the encryption passphrase from a server-side setting, falling back
-- to the generated key above.
CREATE OR REPLACE FUNCTION rentdesk_pii_secret()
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

REVOKE ALL ON FUNCTION rentdesk_pii_secret() FROM PUBLIC;

CREATE OR REPLACE FUNCTION encrypt_sensitive_id(p_plain TEXT)
RETURNS BYTEA
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
    IF p_plain IS NULL OR LENGTH(TRIM(p_plain)) = 0 THEN
        RETURN NULL;
    END IF;
    RETURN pgp_sym_encrypt(p_plain, rentdesk_pii_secret(), 'cipher-algo=aes256, compress-algo=1');
END;
$$;

CREATE OR REPLACE FUNCTION decrypt_sensitive_id(p_cipher BYTEA)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_role user_role;
BEGIN
    v_role := current_app_role();
    IF v_role NOT IN ('FRONT_DESK', 'MANAGER') THEN
        RAISE EXCEPTION 'Akses ditolak: peran % tidak berwenang mendekripsi dokumen identitas.', v_role;
    END IF;
    IF p_cipher IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN pgp_sym_decrypt(p_cipher, rentdesk_pii_secret());
END;
$$;

-- 4. TRIGGER: AUTOMATICALLY ENCRYPT NIK & SIM + HASH ON INSERT/UPDATE
CREATE OR REPLACE FUNCTION trigger_customers_pii_protect()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    IF NEW.is_pii_anonymized = FALSE THEN
        IF NEW.nik IS NOT NULL AND NEW.nik NOT LIKE '%•%' AND NEW.nik != 'REDACTED' THEN
            NEW.nik_encrypted := encrypt_sensitive_id(NEW.nik);
            NEW.nik_hash := encode(digest(NEW.nik, 'sha256'), 'hex');
        END IF;

        IF NEW.sim_number IS NOT NULL AND NEW.sim_number NOT LIKE '%•%' AND NEW.sim_number != 'REDACTED' THEN
            NEW.sim_number_encrypted := encrypt_sensitive_id(NEW.sim_number);
        END IF;

        IF NEW.retention_expires_at IS NULL THEN
            NEW.retention_expires_at := NOW() + INTERVAL '365 days';
        END IF;
    END IF;

    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_customers_pii_protect ON customers;
CREATE TRIGGER trg_customers_pii_protect
BEFORE INSERT OR UPDATE ON customers
FOR EACH ROW
EXECUTE FUNCTION trigger_customers_pii_protect();

-- Backfill encryption for existing rows
UPDATE customers
SET
    nik_encrypted = COALESCE(nik_encrypted, encrypt_sensitive_id(nik)),
    sim_number_encrypted = COALESCE(sim_number_encrypted, encrypt_sensitive_id(sim_number)),
    nik_hash = COALESCE(nik_hash, encode(digest(nik, 'sha256'), 'hex'))
WHERE is_pii_anonymized = FALSE;

-- 5. SAFE MASKED VIEW FOR NON-SENSITIVE DISPLAY
CREATE OR REPLACE VIEW customers_masked WITH (security_barrier = TRUE) AS
SELECT
    id,
    mask_identity_number(nik) AS nik_masked,
    full_name,
    mask_identity_number(sim_number) AS sim_masked,
    mask_identity_number(phone_number) AS phone_masked,
    is_blacklisted,
    blacklist_reason,
    is_pii_anonymized,
    retention_expires_at,
    created_at,
    updated_at
FROM customers;

-- 6. DATA RETENTION POLICY & RIGHT-TO-ERASURE ANONYMIZATION FUNCTIONS
CREATE OR REPLACE FUNCTION anonymize_customer_pii(p_customer_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_has_active_rental BOOLEAN;
BEGIN
    SELECT EXISTS(
        SELECT 1 FROM rentals
        WHERE customer_id = p_customer_id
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
      AND is_pii_anonymized = FALSE;

    INSERT INTO audit_logs (table_name, record_id, action, performed_by, new_data)
    VALUES (
        'customers',
        p_customer_id,
        'PII_ANONYMIZE',
        auth.uid(),
        jsonb_build_object('reason', 'Data retention / right-to-erasure compliance', 'anonymized_at', NOW())
    );

    RETURN FOUND;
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
    FOR v_rec IN
        SELECT c.id
        FROM customers c
        WHERE c.is_pii_anonymized = FALSE
          AND c.retention_expires_at <= NOW()
          AND NOT EXISTS (
              SELECT 1 FROM rentals r
              WHERE r.customer_id = c.id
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

-- Extend retention window automatically when a rental is completed (365 days from last checkout/return)
CREATE OR REPLACE FUNCTION trigger_extend_customer_retention_on_rental()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    UPDATE customers
    SET retention_expires_at = GREATEST(retention_expires_at, NOW() + INTERVAL '365 days')
    WHERE id = NEW.customer_id
      AND is_pii_anonymized = FALSE;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_extend_customer_retention ON rentals;
CREATE TRIGGER trg_extend_customer_retention
AFTER INSERT OR UPDATE ON rentals
FOR EACH ROW
EXECUTE FUNCTION trigger_extend_customer_retention_on_rental();

-- 7. STRICT ROLE-BASED ROW-LEVEL SECURITY (RLS) POLICIES
-- Drop overly permissive legacy policies
DROP POLICY IF EXISTS "Users can view vehicles" ON vehicles;
DROP POLICY IF EXISTS "Users can update vehicles" ON vehicles;
DROP POLICY IF EXISTS "Users can view customers" ON customers;
DROP POLICY IF EXISTS "Users can manage customers" ON customers;
DROP POLICY IF EXISTS "Users can view rentals" ON rentals;
DROP POLICY IF EXISTS "Users can manage rentals" ON rentals;
DROP POLICY IF EXISTS "Users can view inspections" ON inspections;
DROP POLICY IF EXISTS "Users can manage inspections" ON inspections;
DROP POLICY IF EXISTS "Users can view maintenance" ON maintenance_rules;
DROP POLICY IF EXISTS "Users can view maintenance logs" ON maintenance_logs;
DROP POLICY IF EXISTS "Users can view audit logs" ON audit_logs;

ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;

-- Profiles: users read own profile; MANAGER manages all profiles
CREATE POLICY "Profiles: self or manager select"
    ON profiles FOR SELECT TO authenticated
    USING (id = auth.uid() OR current_app_role() = 'MANAGER');

CREATE POLICY "Profiles: manager manage"
    ON profiles FOR ALL TO authenticated
    USING (current_app_role() = 'MANAGER')
    WITH CHECK (current_app_role() = 'MANAGER');

-- Vehicles: all authenticated roles can view; FRONT_DESK (status updates) / MECHANIC / MANAGER can update; MANAGER can insert/delete
CREATE POLICY "Vehicles: authenticated read"
    ON vehicles FOR SELECT TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Vehicles: role-based update"
    ON vehicles FOR UPDATE TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'))
    WITH CHECK (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Vehicles: manager insert delete"
    ON vehicles FOR INSERT TO authenticated
    WITH CHECK (current_app_role() = 'MANAGER');

CREATE POLICY "Vehicles: manager delete"
    ON vehicles FOR DELETE TO authenticated
    USING (current_app_role() = 'MANAGER');

-- Customers (SENSITIVE PII - NIK / KTP / SIM):
-- MECHANIC is strictly blocked from accessing customer PII rows!
CREATE POLICY "Customers PII: front_desk & manager select"
    ON customers FOR SELECT TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: front_desk & manager insert"
    ON customers FOR INSERT TO authenticated
    WITH CHECK (current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: front_desk & manager update"
    ON customers FOR UPDATE TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MANAGER'))
    WITH CHECK (current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Customers PII: manager delete only"
    ON customers FOR DELETE TO authenticated
    USING (current_app_role() = 'MANAGER');

-- Rentals: FRONT_DESK and MANAGER can read/write; MECHANIC read-only for fleet scheduling context
CREATE POLICY "Rentals: authenticated select"
    ON rentals FOR SELECT TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Rentals: front_desk & manager write"
    ON rentals FOR INSERT TO authenticated
    WITH CHECK (current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Rentals: front_desk & manager update"
    ON rentals FOR UPDATE TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MANAGER'))
    WITH CHECK (current_app_role() IN ('FRONT_DESK', 'MANAGER'));

-- Inspections: FRONT_DESK, MECHANIC, MANAGER can read and insert; MANAGER/MECHANIC can update
CREATE POLICY "Inspections: authenticated select"
    ON inspections FOR SELECT TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Inspections: staff insert"
    ON inspections FOR INSERT TO authenticated
    WITH CHECK (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

-- Maintenance Rules & Logs: MECHANIC & MANAGER full access; FRONT_DESK read-only
CREATE POLICY "Maintenance rules: authenticated select"
    ON maintenance_rules FOR SELECT TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance rules: mechanic & manager manage"
    ON maintenance_rules FOR ALL TO authenticated
    USING (current_app_role() IN ('MECHANIC', 'MANAGER'))
    WITH CHECK (current_app_role() IN ('MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance logs: authenticated select"
    ON maintenance_logs FOR SELECT TO authenticated
    USING (current_app_role() IN ('FRONT_DESK', 'MECHANIC', 'MANAGER'));

CREATE POLICY "Maintenance logs: mechanic & manager manage"
    ON maintenance_logs FOR ALL TO authenticated
    USING (current_app_role() IN ('MECHANIC', 'MANAGER'))
    WITH CHECK (current_app_role() IN ('MECHANIC', 'MANAGER'));

-- Audit logs: strictly MANAGER only
CREATE POLICY "Audit logs: manager read only"
    ON audit_logs FOR SELECT TO authenticated
    USING (current_app_role() = 'MANAGER');

-- 8. PRIVATE STORAGE BUCKET FOR KTP / SIM DOCUMENT IMAGES
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'identity-docs',
    'identity-docs',
    FALSE,
    5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
ON CONFLICT (id) DO UPDATE SET
    public = FALSE,
    file_size_limit = 5242880;

DROP POLICY IF EXISTS "Identity docs: front_desk & manager read" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: front_desk & manager upload" ON storage.objects;
DROP POLICY IF EXISTS "Identity docs: manager delete" ON storage.objects;

CREATE POLICY "Identity docs: front_desk & manager read"
    ON storage.objects FOR SELECT TO authenticated
    USING (bucket_id = 'identity-docs' AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Identity docs: front_desk & manager upload"
    ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'identity-docs' AND current_app_role() IN ('FRONT_DESK', 'MANAGER'));

CREATE POLICY "Identity docs: manager delete"
    ON storage.objects FOR DELETE TO authenticated
    USING (bucket_id = 'identity-docs' AND current_app_role() = 'MANAGER');
