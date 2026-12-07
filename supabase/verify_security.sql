-- RentDesk post-deploy security checks.
-- Run in the Supabase SQL editor after `supabase db push`.
-- These are read-only diagnostics: review the output, do not apply blindly.

-- 1. Any policy that still allows everyone (unauthorized `USING (true)`).
SELECT schemaname, tablename, policyname, roles, cmd, qual, with_check
FROM pg_policies
WHERE schemaname IN ('public', 'storage')
  AND (
      COALESCE(qual, '') ILIKE '%true%'
      OR COALESCE(with_check, '') ILIKE '%true%'
  )
ORDER BY schemaname, tablename, policyname;

-- 2. Application-table policies that do not reference the tenant owner.
SELECT schemaname, tablename, policyname, cmd, qual, with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
      'vehicles', 'customers', 'rentals', 'inspections',
      'maintenance_rules', 'maintenance_logs', 'audit_logs'
  )
  AND COALESCE(qual, '') NOT ILIKE '%owner_id%'
  AND COALESCE(with_check, '') NOT ILIKE '%owner_id%'
ORDER BY tablename, policyname;

-- 3. SECURITY DEFINER functions still executable by anonymous callers.
SELECT n.nspname AS schema,
       p.proname,
       pg_get_function_identity_arguments(p.oid) AS args,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_can_execute,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_can_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE p.prosecdef
  AND n.nspname IN ('public', 'private')
ORDER BY n.nspname, p.proname;

-- 4. The committed PII passphrase helper must no longer exist.
SELECT to_regprocedure('public.rentdesk_pii_secret()') AS old_helper_should_be_null;

-- 5. The masked customer view must execute with the caller's RLS.
SELECT c.relname, c.reloptions
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relname = 'customers_masked';

-- 6. The KTP/SIM bucket must be private.
SELECT id, name, public
FROM storage.buckets
WHERE id = 'identity-docs';

-- 7. Step 2: self-service role switching must no longer exist.
SELECT to_regprocedure('public.set_my_active_role(user_role)') AS role_switch_rpc_should_be_null;

-- 8. Step 2: direct writes to rentals/inspections must be revoked.
SELECT table_name,
       has_table_privilege('authenticated', 'public.' || table_name, 'INSERT') AS can_insert,
       has_table_privilege('authenticated', 'public.' || table_name, 'UPDATE') AS can_update,
       has_table_privilege('authenticated', 'public.' || table_name, 'DELETE') AS can_delete
FROM (VALUES ('rentals'), ('inspections')) AS t(table_name);

-- 9. Step 2: authoritative RPCs must exist and must not be callable by anon.
SELECT p.proname,
       pg_get_function_identity_arguments(p.oid) AS args,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_can_execute,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_can_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('create_booking', 'checkout_rental', 'checkin_rental')
ORDER BY p.proname;

-- 10. Step 2: the profile role immutability trigger must exist.
SELECT tgname, tgenabled
FROM pg_trigger
WHERE tgrelid = 'public.profiles'::regclass
  AND tgname = 'trg_profiles_role_immutable';
