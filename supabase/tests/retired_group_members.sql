-- Metadata and referential checks after physical legacy membership retirement.
-- This test supports both the intermediate GM-table retirement and the final
-- legacy-ID retirement; it never prints source or private-row contents.
\set ON_ERROR_STOP on
BEGIN;

DO $check$
DECLARE
  v_has_legacy_membership_id boolean;
  v_mapping_missing boolean;
BEGIN
  IF to_regclass('public.group_members') IS NOT NULL THEN
    RAISE EXCEPTION 'Legacy group membership table remains';
  END IF;
  IF to_regclass('private.retired_group_members_backup') IS NULL THEN
    RAISE EXCEPTION 'Private recovery evidence is missing';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'public.memberships'::regclass
      AND attname = 'legacy_group_member_id'
      AND NOT attisdropped
  ) INTO v_has_legacy_membership_id;

  IF v_has_legacy_membership_id THEN
    -- Intermediate state: the public compatibility column still maps to the
    -- private retired group-member rows.
    EXECUTE $sql$
      SELECT EXISTS (
        SELECT 1
        FROM private.retired_group_members_backup gm
        WHERE NOT EXISTS (
          SELECT 1 FROM public.memberships m
          WHERE m.legacy_group_member_id = gm.id
            AND m.group_id IS NOT DISTINCT FROM gm.group_id
        )
      )
    $sql$ INTO v_mapping_missing;
  ELSE
    -- Final state: the public column is gone; the row-level mapping is retained
    -- in a private rollback table and still points at the original evidence.
    IF to_regclass('private.retired_membership_legacy_group_member_id_backup') IS NULL THEN
      RAISE EXCEPTION 'Private legacy membership-ID mapping is missing';
    END IF;
    SELECT EXISTS (
      SELECT 1
      FROM private.retired_membership_legacy_group_member_id_backup m
      WHERE NOT EXISTS (
        SELECT 1 FROM private.retired_group_members_backup gm
        WHERE gm.id = m.legacy_group_member_id
      )
    ) OR EXISTS (
      SELECT 1
      FROM private.retired_group_members_backup gm
      WHERE NOT EXISTS (
        SELECT 1 FROM private.retired_membership_legacy_group_member_id_backup m
        WHERE m.legacy_group_member_id = gm.id
      )
    ) INTO v_mapping_missing;
  END IF;

  IF v_mapping_missing THEN
    RAISE EXCEPTION 'Historical membership mapping was lost';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private') AND p.prokind='f'
      AND p.prosrc ~* '\m(from|join|update|into)\s+(public\.)?group_members\M'
  ) THEN
    RAISE EXCEPTION 'A runtime function still uses the retired table';
  END IF;
  IF has_table_privilege('anon','private.retired_group_members_backup','SELECT')
    OR has_table_privilege('authenticated','private.retired_group_members_backup','SELECT')
    OR has_table_privilege('service_role','private.retired_group_members_backup','SELECT')
  THEN RAISE EXCEPTION 'Private recovery evidence is accessible to clients'; END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class
    WHERE oid='private.retired_group_members_backup'::regclass)
  THEN RAISE EXCEPTION 'Recovery evidence RLS missing'; END IF;
  RAISE NOTICE 'PASS: legacy table removed, canonical history retained, private backup isolated';
END $check$;

ROLLBACK;
