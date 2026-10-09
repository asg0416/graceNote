-- Apply after detaching ended orphan links and installing history-preserving sync.
BEGIN;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.group_members'::regclass AND conname='group_members_member_directory_id_fkey') THEN
  ALTER TABLE public.group_members ADD CONSTRAINT group_members_member_directory_id_fkey
  FOREIGN KEY(member_directory_id) REFERENCES public.member_directory(id) ON DELETE SET NULL;
 END IF;
END $$;
COMMIT;
