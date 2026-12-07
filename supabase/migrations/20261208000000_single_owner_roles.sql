-- ============================================================================
-- RENTDESK - STEP 2A: SINGLE OWNER PER ACCOUNT (ROLES ARE UI-ONLY)
-- Target: Supabase (PostgreSQL 15+)
--
-- WHY THIS FILE EXISTS
-- The previous model let any authenticated account call `set_my_active_role()`
-- (or update its own `profiles.role`) and self-promote to MANAGER. Because every
-- account also owns all of its own rows (`owner_id = auth.uid()`), the "role"
-- was never a real tenant boundary: it was a self-service label.
--
-- Step 2 replaces that with an honest single-owner model:
--   * Every authenticated account is the owner of its own workspace.
--   * `profiles.role` is assigned by the server (MANAGER) and is immutable for
--     authenticated clients.
--   * The three personas (Kasir / Mekanik / Manajer) are now a UI-only view mode
--     handled in Flutter. Server authorization is owner-only.
--   * PII masking / retention buttons remain in the UI and are still enforced
--     by owner-scoped RPCs, but they are not a multi-user security boundary.
--
-- This migration is intentionally re-runnable: it drops its own policies before
-- recreating them and uses CREATE OR REPLACE for helpers.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. SERVER-ASSIGNED ROLE
-- ----------------------------------------------------------------------------
ALTER TABLE public.profiles ALTER COLUMN role SET DEFAULT 'MANAGER';

UPDATE public.profiles
SET role = 'MANAGER',
    updated_at = NOW()
WHERE role IS DISTINCT FROM 'MANAGER';

-- ----------------------------------------------------------------------------
-- 2. ROLE IMMUTABILITY TRIGGER
-- Authenticated clients may edit their display name / avatar / contact details,
-- but never their role. Service-role and direct database sessions (`auth.uid()`
-- is NULL) keep the ability to provision roles administratively.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.prevent_profile_role_escalation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NOT NULL THEN
        IF TG_OP = 'INSERT' THEN
            NEW.role := 'MANAGER';
        ELSIF TG_OP = 'UPDATE' AND NEW.role IS DISTINCT FROM OLD.role THEN
            RAISE EXCEPTION 'Peran akun ditetapkan oleh server dan tidak dapat diubah dari klien.';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_profiles_role_immutable ON public.profiles;
CREATE TRIGGER trg_profiles_role_immutable
BEFORE INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.prevent_profile_role_escalation();

REVOKE ALL ON FUNCTION public.prevent_profile_role_escalation() FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.prevent_profile_role_escalation() FROM anon';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.prevent_profile_role_escalation() FROM authenticated';
    END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 3. GOOGLE SIGN-UP PROVISIONING NOW CREATES AN OWNER PROFILE
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.handle_new_auth_user_profile()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_name TEXT;
    v_avatar TEXT;
BEGIN
    v_name := COALESCE(
        NULLIF(NEW.raw_user_meta_data->>'full_name', ''),
        NULLIF(NEW.raw_user_meta_data->>'name', ''),
        SPLIT_PART(COALESCE(NEW.email, 'petugas@rentdesk.id'), '@', 1)
    );
    v_avatar := COALESCE(
        NULLIF(NEW.raw_user_meta_data->>'avatar_url', ''),
        NULLIF(NEW.raw_user_meta_data->>'picture', '')
    );

    INSERT INTO public.profiles (id, full_name, email, avatar_url, role)
    VALUES (NEW.id, v_name, NEW.email, v_avatar, 'MANAGER')
    ON CONFLICT (id) DO UPDATE SET
        email = COALESCE(EXCLUDED.email, public.profiles.email),
        avatar_url = COALESCE(EXCLUDED.avatar_url, public.profiles.avatar_url),
        updated_at = NOW();

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_on_auth_user_created_profile ON auth.users;
CREATE TRIGGER trg_on_auth_user_created_profile
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION public.handle_new_auth_user_profile();

REVOKE ALL ON FUNCTION public.handle_new_auth_user_profile() FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.handle_new_auth_user_profile() FROM anon';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.handle_new_auth_user_profile() FROM authenticated';
    END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 4. REMOVE THE SELF-SERVICE ROLE-SWITCH RPC
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.set_my_active_role(user_role);

-- ----------------------------------------------------------------------------
-- 5. REBUILD APPLICATION POLICIES: OWNER-ONLY, ROLE-AGNOSTIC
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

-- Profiles: each account manages its own profile row. Role is locked by the
-- trigger above, so updating the row cannot escalate privileges.
CREATE POLICY "Profiles: self select"
    ON public.profiles FOR SELECT TO authenticated
    USING (id = auth.uid());

CREATE POLICY "Profiles: self insert"
    ON public.profiles FOR INSERT TO authenticated
    WITH CHECK (id = auth.uid());

CREATE POLICY "Profiles: self update"
    ON public.profiles FOR UPDATE TO authenticated
    USING (id = auth.uid())
    WITH CHECK (id = auth.uid());

-- Vehicles: owner-only CRUD.
CREATE POLICY "Vehicles: owner select"
    ON public.vehicles FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Vehicles: owner insert"
    ON public.vehicles FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Vehicles: owner update"
    ON public.vehicles FOR UPDATE TO authenticated
    USING (owner_id = auth.uid())
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Vehicles: owner delete"
    ON public.vehicles FOR DELETE TO authenticated
    USING (owner_id = auth.uid());

-- Customers: owner-only CRUD. PII masking is a UI concern now.
CREATE POLICY "Customers: owner select"
    ON public.customers FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Customers: owner insert"
    ON public.customers FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Customers: owner update"
    ON public.customers FOR UPDATE TO authenticated
    USING (owner_id = auth.uid())
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Customers: owner delete"
    ON public.customers FOR DELETE TO authenticated
    USING (owner_id = auth.uid());

-- Rentals: read-only through RLS. All writes go through the server-authoritative
-- booking / checkout / check-in RPCs added in the next migration.
CREATE POLICY "Rentals: owner select"
    ON public.rentals FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

-- Inspections: read-only through RLS. Written only by the settlement RPCs.
CREATE POLICY "Inspections: owner select"
    ON public.inspections FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

-- Maintenance rules/logs: owner-only CRUD.
CREATE POLICY "Maintenance rules: owner select"
    ON public.maintenance_rules FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Maintenance rules: owner insert"
    ON public.maintenance_rules FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Maintenance rules: owner update"
    ON public.maintenance_rules FOR UPDATE TO authenticated
    USING (owner_id = auth.uid())
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Maintenance rules: owner delete"
    ON public.maintenance_rules FOR DELETE TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Maintenance logs: owner select"
    ON public.maintenance_logs FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

CREATE POLICY "Maintenance logs: owner insert"
    ON public.maintenance_logs FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Maintenance logs: owner update"
    ON public.maintenance_logs FOR UPDATE TO authenticated
    USING (owner_id = auth.uid())
    WITH CHECK (owner_id = auth.uid());

CREATE POLICY "Maintenance logs: owner delete"
    ON public.maintenance_logs FOR DELETE TO authenticated
    USING (owner_id = auth.uid());

-- Audit logs: read-only for the owner; inserted by SECURITY DEFINER RPCs.
CREATE POLICY "Audit logs: owner select"
    ON public.audit_logs FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

-- ----------------------------------------------------------------------------
-- 6. PRIVATE STORAGE BUCKET POLICIES (folder = <auth.uid()>/...)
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

CREATE POLICY "Identity docs: owner read"
    ON storage.objects FOR SELECT TO authenticated
    USING (
        bucket_id = 'identity-docs'
        AND (storage.foldername(name))[1] = auth.uid()::text
    );

CREATE POLICY "Identity docs: owner upload"
    ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'identity-docs'
        AND (storage.foldername(name))[1] = auth.uid()::text
    );

CREATE POLICY "Identity docs: owner delete"
    ON storage.objects FOR DELETE TO authenticated
    USING (
        bucket_id = 'identity-docs'
        AND (storage.foldername(name))[1] = auth.uid()::text
    );

-- ----------------------------------------------------------------------------
-- 7. FUNCTION EXECUTE GRANTS
-- Remove the dropped role-switch RPC from the grant list where it still exists.
-- ----------------------------------------------------------------------------
DO $$
BEGIN
    IF to_regprocedure('public.set_my_active_role(user_role)') IS NOT NULL THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.set_my_active_role(user_role) FROM PUBLIC';
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
            EXECUTE 'REVOKE ALL ON FUNCTION public.set_my_active_role(user_role) FROM authenticated';
        END IF;
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
            EXECUTE 'REVOKE ALL ON FUNCTION public.set_my_active_role(user_role) FROM anon';
        END IF;
    END IF;
END $$;
