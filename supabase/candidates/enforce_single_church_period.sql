-- Canonical person membership periods may overlap within one church only.
-- Exclusion constraints also protect concurrent writes (a trigger-only check does not).
BEGIN;
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA extensions;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.memberships'::regclass AND conname='memberships_one_church_per_period') THEN
  ALTER TABLE public.memberships ADD CONSTRAINT memberships_one_church_per_period
  EXCLUDE USING gist (
    person_id WITH =,
    church_id WITH <>,
    tstzrange(starts_at, ends_at, '[)') WITH &&
  ) DEFERRABLE INITIALLY DEFERRED;
 END IF;
END $$;
COMMIT;
