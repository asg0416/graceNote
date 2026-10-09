BEGIN;
DROP TRIGGER account_person_backlink_people ON public.people;
DROP TRIGGER account_person_backlink_profiles ON public.profiles;
DROP FUNCTION private.enforce_account_person_backlink();
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM private.canonical_account_backlink_backup b
  LEFT JOIN public.people p ON p.id=b.person_id LEFT JOIN public.profiles a ON a.id=b.primary_profile_id
  WHERE p.id IS NULL OR a.id IS NULL OR p.primary_profile_id IS NOT NULL) THEN
  RAISE EXCEPTION 'Backlink changed since migration; automatic restoration refused';
 END IF;
END $$;
UPDATE public.people p SET primary_profile_id=b.primary_profile_id
 FROM private.canonical_account_backlink_backup b WHERE p.id=b.person_id;
DROP TABLE private.canonical_account_backlink_backup;
COMMIT;
