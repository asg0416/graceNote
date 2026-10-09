-- Repair only an unattached platform-master account, never infer a new identity.
-- Keep the pre-change profile in a private backup before applying.
BEGIN;
UPDATE public.profiles pr SET person_id=NULL
WHERE pr.is_master=true AND pr.church_id IS NULL AND pr.department_id IS NULL
 AND pr.person_id IS NOT NULL
 AND NOT EXISTS (SELECT 1 FROM public.people p WHERE p.id=pr.person_id)
 AND NOT EXISTS (SELECT 1 FROM public.member_directory md WHERE md.profile_id=pr.id)
 AND NOT EXISTS (SELECT 1 FROM public.member_profiles mp WHERE mp.profile_id=pr.id)
 AND NOT EXISTS (SELECT 1 FROM public.group_members gm WHERE gm.profile_id=pr.id)
 AND NOT EXISTS (SELECT 1 FROM public.person_identifiers pi WHERE pi.source_id=pr.id);
-- AFTER triggers materialize the person within the same transaction. Immediate
-- constraints would reject normal onboarding before those triggers can run.
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.profiles'::regclass AND conname='profiles_person_id_fkey') THEN
   ALTER TABLE public.profiles ADD CONSTRAINT profiles_person_id_fkey
   FOREIGN KEY(person_id) REFERENCES public.people(id) DEFERRABLE INITIALLY DEFERRED;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.member_directory'::regclass AND conname='member_directory_person_id_fkey') THEN
   ALTER TABLE public.member_directory ADD CONSTRAINT member_directory_person_id_fkey
   FOREIGN KEY(person_id) REFERENCES public.people(id) DEFERRABLE INITIALLY DEFERRED;
 END IF;
END $$;
COMMIT;
