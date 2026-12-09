-- ============================================================================
-- RENTDESK - MANAGER VIEW PIN
-- Target: Supabase (PostgreSQL 15+)
--
-- WHY
-- The Kasir / Mekanik / Manajer personas are a UI-only view mode, but the
-- Manajer screens (reports, retention, fleet pricing) should not be reachable
-- by anyone who walks up to an unlocked screen. The app gates that view behind
-- a PIN and stores only the SHA-256 hash of it here, so the plaintext PIN never
-- leaves the device and every browser signed in as the same owner uses the same
-- PIN.
--
-- Scope: one row per owner (single-owner model, same as every other table).
-- `owner_id` is filled by the shared `trigger_enforce_owner_id()` trigger, so
-- clients never send it, and RLS keeps other authenticated accounts out.
--
-- This file is re-runnable: it uses IF NOT EXISTS / DROP ... IF EXISTS.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.manager_settings (
    owner_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    manager_pin_hash TEXT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.manager_settings IS
    'Per-account setting for the Manajer view PIN (sha256 hex only).';

-- Same owner enforcement as vehicles/customers/maintenance_rules.
DROP TRIGGER IF EXISTS trg_manager_settings_owner ON public.manager_settings;
CREATE TRIGGER trg_manager_settings_owner
BEFORE INSERT OR UPDATE ON public.manager_settings
FOR EACH ROW EXECUTE FUNCTION public.trigger_enforce_owner_id();

-- Owner-only RLS (mirrors the maintenance_rules policy set).
ALTER TABLE public.manager_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Manager settings: owner select" ON public.manager_settings;
CREATE POLICY "Manager settings: owner select"
    ON public.manager_settings FOR SELECT TO authenticated
    USING (owner_id = auth.uid());

DROP POLICY IF EXISTS "Manager settings: owner insert" ON public.manager_settings;
CREATE POLICY "Manager settings: owner insert"
    ON public.manager_settings FOR INSERT TO authenticated
    WITH CHECK (owner_id = auth.uid());

DROP POLICY IF EXISTS "Manager settings: owner update" ON public.manager_settings;
CREATE POLICY "Manager settings: owner update"
    ON public.manager_settings FOR UPDATE TO authenticated
    USING (owner_id = auth.uid())
    WITH CHECK (owner_id = auth.uid());

DROP POLICY IF EXISTS "Manager settings: owner delete" ON public.manager_settings;
CREATE POLICY "Manager settings: owner delete"
    ON public.manager_settings FOR DELETE TO authenticated
    USING (owner_id = auth.uid());

-- Keep updated_at honest without trusting the client.
CREATE OR REPLACE FUNCTION public.touch_manager_settings_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_manager_settings_touch ON public.manager_settings;
CREATE TRIGGER trg_manager_settings_touch
BEFORE UPDATE ON public.manager_settings
FOR EACH ROW EXECUTE FUNCTION public.touch_manager_settings_updated_at();

REVOKE ALL ON FUNCTION public.touch_manager_settings_updated_at() FROM PUBLIC;

-- Ask PostgREST to pick the new table up immediately (dashboard SQL editor).
NOTIFY pgrst, 'reload schema';
