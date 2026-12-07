-- ============================================================================
-- RENTDESK - GOOGLE OAUTH PROFILES PROVISIONING & SELF-SERVICE RLS
-- Target: Supabase (PostgreSQL 15+)
-- Ensures first-time Google Sign-In users automatically receive a `profiles` row
-- linked to `auth.uid()` so role-based RLS policies enforce cleanly.
-- ============================================================================

ALTER TABLE profiles
    ADD COLUMN IF NOT EXISTS email TEXT,
    ADD COLUMN IF NOT EXISTS avatar_url TEXT;

-- Allow newly authenticated Google users to provision/update their own profile row
DROP POLICY IF EXISTS "Profiles: self insert" ON profiles;
CREATE POLICY "Profiles: self insert"
    ON profiles FOR INSERT TO authenticated
    WITH CHECK (id = auth.uid());

DROP POLICY IF EXISTS "Profiles: self update" ON profiles;
CREATE POLICY "Profiles: self update"
    ON profiles FOR UPDATE TO authenticated
    USING (id = auth.uid())
    WITH CHECK (id = auth.uid());

-- Trigger on auth.users to auto-create profile on Google OAuth signup
CREATE OR REPLACE FUNCTION handle_new_auth_user_profile()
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
    VALUES (NEW.id, v_name, NEW.email, v_avatar, 'FRONT_DESK')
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
EXECUTE FUNCTION handle_new_auth_user_profile();
