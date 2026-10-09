-- Narrow the exposed public schema to the reviewed anonymous allowlist.
--
-- The allowlist is deliberately small:
--   * public_church_list / public_department_list are the curated onboarding
--     views used by the unauthenticated admin registration page.
--   * app_config exposes only the non-secret edge-function URL through its
--     existing RLS policy.
--   * service_policy_versions is the public policy-version projection.
--
-- The two existing compatibility readers below remain executable by anon.
-- They return no account authority for an anonymous caller and existing RLS
-- compatibility tests depend on their harmless NULL/false result:
--   public.get_my_matched_church_id()
--   public.is_admin_approved(uuid)
--
-- This candidate changes ACLs only. It does not read application rows, alter
-- RLS policies, change view security mode, or change authenticated/service_role
-- privileges. Apply only to the isolated local clone first.

BEGIN;

DO $preflight$
DECLARE
  v_name text;
  v_signature text;
  v_oid oid;
  v_relkind "char";
  v_sd_anon_count integer;
  v_deny_tables constant text[] := ARRAY[
    'ai_request_logs',
    'attendance',
    'attendance_roster_snapshot_events',
    'attendance_roster_snapshot_members',
    'attendance_roster_snapshots',
    'churches',
    'debug_logs',
    'departments',
    'families',
    'fcm_tokens',
    'group_week_record_submissions',
    'groups',
    'iam_survey_responses',
    'in_app_messages',
    'inquiries',
    'inquiry_responses',
    'member_directory',
    'memberships',
    'newsletters',
    'no_meeting_days',
    'notice_reads',
    'notices',
    'notification_dedup',
    'people',
    'person_department_lifecycle_events',
    'prayer_ai_backups',
    'prayer_interactions',
    'profiles',
    'regrouping_plan_assignments',
    'regrouping_plan_groups',
    'regrouping_seasons',
    'weeks'
  ];
  v_target_functions constant text[] := ARRAY[
    'public.apply_regrouping_season(uuid)',
    'public.cancel_new_member_group_no_meeting(uuid,uuid,uuid,uuid)',
    'public.check_group_leader_permission(uuid,uuid,text)',
    'public.check_is_master()',
    'public.create_regrouping_season(uuid,uuid,text,date,date)',
    'public.create_regrouping_season(uuid,uuid,text,date)',
    'public.delete_self_in_onboarding()',
    'public.get_church_member_counts()',
    'public.get_my_church_id()',
    'public.get_my_profile()',
    'public.is_in_church(uuid)',
    'public.is_leader(uuid)',
    'public.mark_new_member_group_no_meeting(uuid,uuid,uuid,uuid,text)',
    'public.register_current_regrouping_season(uuid,uuid,text,date,date)',
    'public.register_current_regrouping_season(uuid,uuid,text,date)',
    'public.save_regrouping_season_draft(uuid,jsonb,jsonb)',
    'public.sync_current_regrouping_season_plan_from_live(uuid)',
    'public.update_current_regrouping_group_periods(uuid,jsonb)',
    'public.update_regrouping_season(uuid,text,date,date)',
    'public.update_regrouping_season(uuid,text,date)'
  ];
BEGIN
  -- The four allowlisted objects are intentionally excluded from this revoke.
  -- A deny-list object may already lack anon SELECT in the restored baseline;
  -- that is an already-safe state and REVOKE below remains idempotent.
  FOREACH v_name IN ARRAY v_deny_tables LOOP
    SELECT c.oid, c.relkind
      INTO v_oid, v_relkind
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_name;

    IF v_oid IS NULL OR v_relkind <> 'r' THEN
      RAISE EXCEPTION 'ACL preflight: expected public base table is missing: %', v_name;
    END IF;
    -- Removing PUBLIC is safe only when the current catalog has no PUBLIC
    -- grant on these tables. This candidate does not change authenticated or
    -- service_role table ACLs.
    IF EXISTS (
      SELECT 1
      FROM aclexplode(COALESCE(
        (SELECT c.relacl FROM pg_class AS c WHERE c.oid = v_oid),
        acldefault('r'::"char", (SELECT c.relowner FROM pg_class AS c WHERE c.oid = v_oid))
      )) AS acl
      WHERE acl.grantee = 0
    ) THEN
      RAISE EXCEPTION 'ACL preflight: unexpected PUBLIC table grant requires reviewed role-specific restoration: public.%', v_name;
    END IF;

  END LOOP;

  -- app_config is the one base table retained for the existing non-secret
  -- edge URL policy. It is normalized from anon ALL to anon SELECT only.
  SELECT c.oid, c.relkind
    INTO v_oid, v_relkind
  FROM pg_class AS c
  JOIN pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'app_config';
  IF v_oid IS NULL OR v_relkind <> 'r' THEN
    RAISE EXCEPTION 'ACL preflight: app_config base table is missing';
  END IF;
  IF NOT (SELECT c.relrowsecurity FROM pg_class c WHERE c.oid = v_oid) THEN
    RAISE EXCEPTION 'ACL preflight: app_config row-level security is not enabled';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'app_config'
      AND policyname = 'Read edge function base url from app_config'
      AND cmd = 'SELECT'
      AND 'anon' = ANY (roles)
      AND coalesce(qual, '') ~* 'key\s*=\s*''edge_function_base_url'''
  ) THEN
    RAISE EXCEPTION 'ACL preflight: restricted anon edge URL policy is missing';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM aclexplode(COALESCE(
      (SELECT c.relacl FROM pg_class AS c WHERE c.oid = v_oid),
      acldefault('r'::"char", (SELECT c.relowner FROM pg_class AS c WHERE c.oid = v_oid))
    )) AS acl
    WHERE acl.grantee = 0
  ) THEN
    RAISE EXCEPTION 'ACL preflight: unexpected PUBLIC grant on public.app_config';
  END IF;
  -- Curated views and the policy-version table are an explicit allowlist. Do
  -- not alter their view security mode or their existing read contract here.
  FOREACH v_name IN ARRAY ARRAY['public_church_list', 'public_department_list', 'service_policy_versions'] LOOP
    SELECT c.oid, c.relkind
      INTO v_oid, v_relkind
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_name;
    IF v_oid IS NULL
       OR (v_name IN ('public_church_list', 'public_department_list') AND v_relkind <> 'v')
       OR (v_name = 'service_policy_versions' AND v_relkind <> 'r')
       OR NOT has_table_privilege('anon', v_oid, 'SELECT') THEN
      RAISE EXCEPTION 'ACL preflight: allowlisted read source is missing or not readable: public.%', v_name;
    END IF;
  END LOOP;

  SELECT count(*)
    INTO v_sd_anon_count
  FROM pg_proc AS p
  JOIN pg_namespace AS n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.prosecdef
    AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF v_sd_anon_count <> 22 THEN
    RAISE EXCEPTION 'ACL preflight: expected 22 anonymous SECURITY DEFINER functions, found %', v_sd_anon_count;
  END IF;

  FOREACH v_signature IN ARRAY v_target_functions LOOP
    v_oid := to_regprocedure(v_signature);
    IF v_oid IS NULL THEN
      RAISE EXCEPTION 'ACL preflight: target function is missing: %', v_signature;
    END IF;
    IF NOT (SELECT p.prosecdef FROM pg_proc AS p WHERE p.oid = v_oid) THEN
      RAISE EXCEPTION 'ACL preflight: target is not SECURITY DEFINER: %', v_signature;
    END IF;
    IF NOT has_function_privilege('anon', v_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'ACL preflight: expected anonymous EXECUTE is missing: %', v_signature;
    END IF;
    IF NOT has_function_privilege('authenticated', v_oid, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'ACL preflight: authenticated/service_role EXECUTE missing: %', v_signature;
    END IF;
  END LOOP;

  FOREACH v_signature IN ARRAY ARRAY[
    'public.get_my_matched_church_id()',
    'public.is_admin_approved(uuid)'
  ] LOOP
    v_oid := to_regprocedure(v_signature);
    IF v_oid IS NULL
       OR NOT (SELECT p.prosecdef FROM pg_proc AS p WHERE p.oid = v_oid)
       OR NOT has_function_privilege('anon', v_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'ACL preflight: required compatibility reader grant is missing: %', v_signature;
    END IF;
  END LOOP;
END
$preflight$;

DO $revoke_tables$
DECLARE
  v_name text;
BEGIN
  FOREACH v_name IN ARRAY ARRAY[
    'ai_request_logs',
    'attendance',
    'attendance_roster_snapshot_events',
    'attendance_roster_snapshot_members',
    'attendance_roster_snapshots',
    'churches',
    'debug_logs',
    'departments',
    'families',
    'fcm_tokens',
    'group_week_record_submissions',
    'groups',
    'iam_survey_responses',
    'in_app_messages',
    'inquiries',
    'inquiry_responses',
    'member_directory',
    'memberships',
    'newsletters',
    'no_meeting_days',
    'notice_reads',
    'notices',
    'notification_dedup',
    'people',
    'person_department_lifecycle_events',
    'prayer_ai_backups',
    'prayer_interactions',
    'profiles',
    'regrouping_plan_assignments',
    'regrouping_plan_groups',
    'regrouping_seasons',
    'weeks'
  ] LOOP
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon', v_name);
  END LOOP;
END
$revoke_tables$;

-- Keep only the existing policy-approved read on the non-secret config table.
REVOKE ALL ON TABLE public.app_config FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.app_config TO anon;

DO $revoke_functions$
DECLARE
  v_signature text;
BEGIN
  FOREACH v_signature IN ARRAY ARRAY[
    'public.apply_regrouping_season(uuid)',
    'public.cancel_new_member_group_no_meeting(uuid,uuid,uuid,uuid)',
    'public.check_group_leader_permission(uuid,uuid,text)',
    'public.check_is_master()',
    'public.create_regrouping_season(uuid,uuid,text,date,date)',
    'public.create_regrouping_season(uuid,uuid,text,date)',
    'public.delete_self_in_onboarding()',
    'public.get_church_member_counts()',
    'public.get_my_church_id()',
    'public.get_my_profile()',
    'public.is_in_church(uuid)',
    'public.is_leader(uuid)',
    'public.mark_new_member_group_no_meeting(uuid,uuid,uuid,uuid,text)',
    'public.register_current_regrouping_season(uuid,uuid,text,date,date)',
    'public.register_current_regrouping_season(uuid,uuid,text,date)',
    'public.save_regrouping_season_draft(uuid,jsonb,jsonb)',
    'public.sync_current_regrouping_season_plan_from_live(uuid)',
    'public.update_current_regrouping_group_periods(uuid,jsonb)',
    'public.update_regrouping_season(uuid,text,date,date)',
    'public.update_regrouping_season(uuid,text,date)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', v_signature);
    -- These roles had explicit EXECUTE in the local pg_catalog snapshot. The
    -- grant makes the preservation contract explicit after PUBLIC is removed.
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', v_signature);
  END LOOP;
END
$revoke_functions$;

COMMIT;
