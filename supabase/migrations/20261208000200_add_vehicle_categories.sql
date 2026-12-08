-- Add Sedan and Sport to the vehicle category enum.
--
-- PostgreSQL cannot add two enum values in one transaction on older servers,
-- so each statement is independent. `IF NOT EXISTS` keeps this migration safe
-- to re-run from the SQL editor.
alter type public.vehicle_category add value if not exists 'SEDAN';
alter type public.vehicle_category add value if not exists 'SPORT';

notify pgrst, 'reload schema';
