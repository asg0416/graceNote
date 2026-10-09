-- Canonical account/directory consistency guard without direct directory joins.
--
-- memberships.legacy_member_directory_id is the compatibility pointer used to
-- verify that a legacy projection still names the canonical person. Profile
-- reassignment is checked against canonical membership and department-detail
-- history, and people.primary_profile_id remains the reverse account link.
-- Existing projection writes, trigger names/timing, error messages, security,
-- and ACLs remain unchanged. No DEV or remote database is accessed.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_definition text;
  v_kind "char";
  v_volatility "char";
  v_security boolean;
  v_md_occurrences integer;
  v_trigger_count integer;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regprocedure('public.check_account_directory_person_consistency()') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical consistency sources or target function are missing';
  END IF;

  SELECT p.prokind, p.provolatile, p.prosecdef,
         pg_get_functiondef(p.oid),
         (length(lower(pg_get_functiondef(p.oid)))
           - length(replace(lower(pg_get_functiondef(p.oid)), 'public.member_directory', '')))
           / length('public.member_directory')
    INTO v_kind, v_volatility, v_security, v_definition, v_md_occurrences
  FROM pg_proc p
  WHERE p.oid = 'public.check_account_directory_person_consistency()'::regprocedure;

  IF v_kind <> 'f' OR v_volatility <> 'v' OR NOT v_security THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'consistency guard security/volatility contract changed';
  END IF;
  -- The candidate is safe to replay after a local rollback/retry.  The
  -- captured function has two projection joins; an already-converted local
  -- function has none.  Do not require profile_id, which is intentionally
  -- removed from the canonical implementation.
  IF v_md_occurrences NOT IN (0, 2)
     OR position('TG_TABLE_NAME' IN v_definition) = 0
     OR position('person_id' IN lower(v_definition)) = 0
     OR position('Account and directory person links must match.' IN v_definition) = 0
     OR position('Use the explicit account linking workflow.' IN v_definition) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'consistency guard source no longer matches the bounded conversion contract';
  END IF;

  SELECT count(*) INTO v_trigger_count
  FROM pg_trigger t
  WHERE t.tgfoid = 'public.check_account_directory_person_consistency()'::regprocedure
    AND t.tgenabled = 'O';
  IF v_trigger_count <> 2 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'both deferred consistency triggers are required';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.check_account_directory_person_consistency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_current_person_id uuid;
BEGIN
  IF TG_TABLE_NAME = 'profiles' THEN
    -- This is a deferred constraint trigger.  NEW can be an earlier queued
    -- image when a profile is first created with a NULL person_id and linked
    -- later in the same transaction. Read the current transaction row so the
    -- final account/person relationship is compared.
    SELECT p.person_id
    INTO v_current_person_id
    FROM public.profiles p
    WHERE p.id = NEW.id;

    -- A profile cannot be detached from a person that already has canonical
    -- membership or department-owned detail history. This preserves the old
    -- account/directory safety boundary without reading the projection table.
    IF TG_OP = 'UPDATE'
       AND OLD.person_id IS NOT NULL
       AND v_current_person_id IS DISTINCT FROM OLD.person_id
       AND (
         EXISTS (
           SELECT 1
           FROM public.memberships m
           WHERE m.person_id = OLD.person_id
         )
         OR EXISTS (
           SELECT 1
           FROM public.person_department_details details
           WHERE details.person_id = OLD.person_id
         )
       ) THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Account and directory person links must match.';
    END IF;

    -- people.primary_profile_id is the canonical reverse account link. The
    -- dedicated deferred backlink trigger enforces the same invariant on the
    -- people table; this check keeps profile writes fail-closed as well.
    IF EXISTS (
      SELECT 1
      FROM public.people person
      WHERE person.primary_profile_id = NEW.id
        AND person.id IS DISTINCT FROM v_current_person_id
    ) THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Account and directory person links must match.';
    END IF;
  ELSE
    -- A legacy projection may retain several historical memberships, but all
    -- memberships carrying its compatibility pointer must name the same
    -- canonical person. Department/group period history is left untouched.
    IF EXISTS (
      SELECT 1
      FROM public.memberships m
      WHERE m.legacy_member_directory_id = NEW.id
        AND m.person_id IS DISTINCT FROM NEW.person_id
    ) THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Use the explicit account linking workflow.';
    END IF;
  END IF;
  RETURN NULL;
END;
$function$;

DO $verify$
DECLARE
  v_definition text;
BEGIN
  SELECT pg_get_functiondef('public.check_account_directory_person_consistency()'::regprocedure)
    INTO v_definition;
  IF position('public.member_directory' IN lower(v_definition)) > 0
     OR v_definition ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'consistency guard still directly reads a retired projection/group source';
  END IF;
  IF position('public.people' IN lower(v_definition)) = 0
     OR position('public.memberships' IN lower(v_definition)) = 0
     OR position('public.person_department_details' IN lower(v_definition)) = 0
     OR position('legacy_member_directory_id' IN lower(v_definition)) = 0
     OR position('primary_profile_id' IN lower(v_definition)) = 0
     OR position('OLD.person_id' IN v_definition) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical people/membership/detail consistency checks are missing';
  END IF;
  IF position('Account and directory person links must match.' IN v_definition) = 0
     OR position('Use the explicit account linking workflow.' IN v_definition) = 0
     OR position('RETURN NULL' IN v_definition) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'consistency guard error/trigger contract changed';
  END IF;
  RAISE NOTICE 'PASS: consistency guard uses people/memberships/person_department_details without direct member_directory joins.';
END
$verify$;

COMMIT;
