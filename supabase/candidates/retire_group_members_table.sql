-- Requires canonical permission, directory, lifecycle, account and erasure writers.
-- The private backup stays on the same database and is inaccessible to clients.
BEGIN;
LOCK TABLE public.group_members,public.memberships,public.attendance IN ACCESS EXCLUSIVE MODE;
DO $$ BEGIN
  IF to_regclass('private.retired_group_members_backup') IS NOT NULL THEN
    RAISE EXCEPTION 'Retirement backup already exists; inspect before applying';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private') AND p.prokind='f'
      AND p.proname NOT IN ('sync_directory_to_group_members',
        'phase2_end_membership_on_group_member_delete','phase2_sync_group_member',
        'guard_group_member_authority','guard_group_member_directory_reference')
      AND p.prosrc ~* '\m(from|join|update|into)\s+(public\.)?group_members\M'
  ) THEN RAISE EXCEPTION 'A live SQL writer or reader still depends on group_members'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.group_members gm
    WHERE NOT EXISTS (SELECT 1 FROM public.memberships m WHERE m.legacy_group_member_id=gm.id)
  ) THEN RAISE EXCEPTION 'Legacy membership without canonical history; refusing retirement'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.group_members gm
    JOIN public.memberships m ON m.legacy_group_member_id=gm.id
    LEFT JOIN public.member_directory md ON md.id=gm.member_directory_id
    WHERE m.group_id IS DISTINCT FROM gm.group_id
      OR (md.person_id IS NOT NULL AND m.person_id IS DISTINCT FROM md.person_id)
  ) THEN RAISE EXCEPTION 'Legacy membership identity differs from canonical history'; END IF;
END $$;
CREATE TABLE private.retired_group_members_backup AS TABLE public.group_members;
ALTER TABLE private.retired_group_members_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.retired_group_members_backup FROM PUBLIC,anon,authenticated,service_role;
COMMENT ON TABLE private.retired_group_members_backup IS
  'Privileged rollback evidence for retired duplicate group membership rows. No client access.';
DO $$ BEGIN
  IF EXISTS ((SELECT * FROM public.group_members EXCEPT SELECT * FROM private.retired_group_members_backup)
      UNION ALL (SELECT * FROM private.retired_group_members_backup EXCEPT SELECT * FROM public.group_members))
  THEN RAISE EXCEPTION 'Retirement backup differs from source'; END IF;
END $$;
ALTER TABLE public.attendance DROP CONSTRAINT attendance_group_member_id_fkey;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_legacy_group_member_id_fkey;
DROP TABLE public.group_members RESTRICT;
DROP FUNCTION public.sync_directory_to_group_members() RESTRICT;
DROP FUNCTION public.phase2_end_membership_on_group_member_delete() RESTRICT;
DROP FUNCTION public.phase2_sync_group_member() RESTRICT;
DROP FUNCTION public.guard_group_member_authority() RESTRICT;
DROP FUNCTION public.guard_group_member_directory_reference() RESTRICT;
COMMENT ON COLUMN public.memberships.legacy_group_member_id IS
  'Historical import reference only. No live table or authority; mapping retained in private retirement backup.';
COMMENT ON COLUMN public.attendance.group_member_id IS
  'Historical import reference only. Current record identity is week/person/recorded_group.';
COMMIT;
