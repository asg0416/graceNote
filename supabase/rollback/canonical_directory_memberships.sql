-- Roll back canonical_directory_memberships.sql.
--
-- This restores the legacy member_directory -> group_members trigger edges and
-- a mirror-free version of the former Phase 2 directory sync.  The canonical
-- person tables remain the source for identity; the legacy function itself is
-- required by the two restored triggers and must still exist at rollback time.

BEGIN;

SET LOCAL check_function_bodies = off;

DO $$
BEGIN
  IF to_regprocedure('public.sync_directory_to_group_members()') IS NULL THEN
    RAISE EXCEPTION
      'Cannot restore member_directory legacy triggers: sync_directory_to_group_members() is retired';
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.phase2_sync_member_directory()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_person_id uuid;
  v_group_id uuid;
BEGIN
  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  v_person_id := public.phase2_upsert_person(
    NEW.church_id,
    NEW.person_id,
    NEW.profile_id,
    NEW.id,
    NEW.full_name,
    NEW.phone
  );

  SELECT g.id
  INTO v_group_id
  FROM public.groups AS g
  WHERE g.church_id = NEW.church_id
    AND g.department_id IS NOT DISTINCT FROM NEW.department_id
    AND g.name IS NOT DISTINCT FROM NULLIF(BTRIM(NEW.group_name), '')
  ORDER BY g.is_active DESC NULLS LAST, g.created_at DESC NULLS LAST, g.id
  LIMIT 1;

  IF COALESCE(NEW.is_active, true) THEN
    UPDATE public.memberships AS m
    SET status = 'ended',
        ends_at = GREATEST(
          m.starts_at,
          LEAST(COALESCE(m.ends_at, now()), now())
        ),
        updated_at = now()
    WHERE m.church_id = NEW.church_id
      AND m.department_id IS NOT DISTINCT FROM NEW.department_id
      AND m.person_id = v_person_id
      AND m.status = 'active'
      AND m.group_id IS NOT DISTINCT FROM v_group_id
      AND m.legacy_member_directory_id IS DISTINCT FROM NEW.id;
  END IF;

  IF v_group_id IS NULL
     OR NOT EXISTS (
       SELECT 1
       FROM public.group_members AS gm
       WHERE gm.member_directory_id = NEW.id
         AND gm.is_active = true
     )
  THEN
    INSERT INTO public.memberships (
      person_id,
      church_id,
      department_id,
      group_id,
      role,
      status,
      starts_at,
      ends_at,
      legacy_member_directory_id
    )
    VALUES (
      v_person_id,
      NEW.church_id,
      NEW.department_id,
      v_group_id,
      CASE WHEN NEW.role_in_group = 'leader' THEN 'leader' ELSE 'member' END,
      CASE WHEN COALESCE(NEW.is_active, true) THEN 'active' ELSE 'inactive' END,
      CASE
        WHEN COALESCE(NEW.is_active, true)
          THEN COALESCE(NEW.joined_at, NEW.created_at, now())
        ELSE LEAST(
          COALESCE(NEW.joined_at, NEW.created_at, now()),
          COALESCE(NEW.left_at, now())
        )
      END,
      CASE
        WHEN COALESCE(NEW.is_active, true) THEN NULL
        ELSE GREATEST(
          CASE
            WHEN COALESCE(NEW.is_active, true)
              THEN COALESCE(NEW.joined_at, NEW.created_at, now())
            ELSE LEAST(
              COALESCE(NEW.joined_at, NEW.created_at, now()),
              COALESCE(NEW.left_at, now())
            )
          END,
          COALESCE(NEW.left_at, now())
        )
      END,
      NEW.id
    )
    ON CONFLICT (legacy_member_directory_id)
      WHERE legacy_group_member_id IS NULL
        AND legacy_member_directory_id IS NOT NULL
    DO UPDATE SET
      person_id = EXCLUDED.person_id,
      church_id = EXCLUDED.church_id,
      department_id = EXCLUDED.department_id,
      group_id = EXCLUDED.group_id,
      role = EXCLUDED.role,
      status = EXCLUDED.status,
      starts_at = EXCLUDED.starts_at,
      ends_at = EXCLUDED.ends_at,
      updated_at = now();
  ELSE
    UPDATE public.memberships AS m
    SET status = 'ended',
        ends_at = GREATEST(
          m.starts_at,
          LEAST(COALESCE(m.ends_at, now()), now())
        ),
        updated_at = now()
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.legacy_group_member_id IS NULL
      AND m.status = 'active';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS on_directory_group_change ON public.member_directory;

DROP TRIGGER IF EXISTS on_member_directory_membership_sync ON public.member_directory;
CREATE TRIGGER on_member_directory_membership_sync
AFTER INSERT OR UPDATE OF profile_id, group_name, role_in_group, is_active
ON public.member_directory
FOR EACH ROW EXECUTE FUNCTION public.sync_directory_to_group_members();

COMMIT;
