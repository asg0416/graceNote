-- Metadata-only regression for anon_public_access_boundary.sql.
-- No application rows are selected or inserted. Run after the candidate on an
-- isolated local clone; the test transaction is rolled back.

\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF to_regclass('public.member_directory') IS NOT NULL OR to_regclass('public.group_members') IS NOT NULL OR to_regclass('public.member_profiles') IS NOT NULL OR to_regclass('public.person_identifiers') IS NOT NULL THEN
 RAISE EXCEPTION 'FAIL: retired identity tables remain'; END IF;
END $$;

DO $verify$
DECLARE
  v_name text;
  v_signature text;
  v_oid oid;
  v_relkind "char";
  v_priv text;
  v_sd_anon_count integer;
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
    SELECT c.oid, c.relkind
      INTO v_oid, v_relkind
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_name;
    IF v_oid IS NULL OR v_relkind <> 'r' THEN
      RAISE EXCEPTION 'FAIL: denied table missing: public.%', v_name;
    END IF;
    FOREACH v_priv IN ARRAY ARRAY[
      'SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN'
    ] LOOP
      IF has_table_privilege('anon', v_oid, v_priv) THEN
        RAISE EXCEPTION 'FAIL: anon % remains on public.%', v_priv, v_name;
      END IF;
      IF NOT has_table_privilege('authenticated', v_oid, v_priv)
         OR NOT has_table_privilege('service_role', v_oid, v_priv) THEN
        RAISE EXCEPTION 'FAIL: authenticated/service_role % was lost on public.%', v_priv, v_name;
      END IF;
    END LOOP;
    IF EXISTS (
      SELECT 1
      FROM aclexplode(COALESCE(
        (SELECT c.relacl FROM pg_class AS c WHERE c.oid = v_oid),
        acldefault('r'::"char", (SELECT c.relowner FROM pg_class AS c WHERE c.oid = v_oid))
      )) AS acl
      WHERE acl.grantee = 0
    ) THEN
      RAISE EXCEPTION 'FAIL: PUBLIC grant remains on public.%', v_name;
    END IF;
  END LOOP;

  -- app_config remains readable only through its existing RLS-filtered SELECT.
  IF NOT has_table_privilege('anon', 'public.app_config', 'SELECT')
     OR has_table_privilege('anon', 'public.app_config', 'INSERT')
     OR has_table_privilege('anon', 'public.app_config', 'UPDATE')
     OR has_table_privilege('anon', 'public.app_config', 'DELETE')
     OR has_table_privilege('anon', 'public.app_config', 'TRUNCATE')
     OR has_table_privilege('anon', 'public.app_config', 'REFERENCES')
     OR has_table_privilege('anon', 'public.app_config', 'TRIGGER')
     OR has_table_privilege('anon', 'public.app_config', 'MAINTAIN') THEN
    RAISE EXCEPTION 'FAIL: app_config anonymous ACL is broader than SELECT';
  END IF;
  FOREACH v_priv IN ARRAY ARRAY[
    'SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN'
  ] LOOP
    IF NOT has_table_privilege('authenticated', 'public.app_config', v_priv)
       OR NOT has_table_privilege('service_role', 'public.app_config', v_priv) THEN
      RAISE EXCEPTION 'FAIL: app_config authenticated/service_role % was lost', v_priv;
    END IF;
  END LOOP;

  -- The two curated onboarding views and policy-version table remain a
  -- read-only anonymous allowlist. Their view security mode is untouched.
  FOREACH v_name IN ARRAY ARRAY['public_church_list', 'public_department_list', 'service_policy_versions'] LOOP
    SELECT c.oid, c.relkind, coalesce(c.reloptions::text, '')
      INTO v_oid, v_relkind, v_signature
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_name;
    IF v_oid IS NULL
       OR (v_name IN ('public_church_list', 'public_department_list') AND v_relkind <> 'v')
       OR (v_name = 'service_policy_versions' AND v_relkind <> 'r')
       OR NOT has_table_privilege('anon', v_oid, 'SELECT')
       OR has_table_privilege('anon', v_oid, 'INSERT')
       OR has_table_privilege('anon', v_oid, 'UPDATE')
       OR has_table_privilege('anon', v_oid, 'DELETE') THEN
      RAISE EXCEPTION 'FAIL: allowlisted read ACL changed or source missing: public.%', v_name;
    END IF;
    IF v_name IN ('public_church_list', 'public_department_list')
       AND v_signature ~* 'security_invoker[[:space:]]*=[[:space:]]*true' THEN
      RAISE EXCEPTION 'FAIL: curated onboarding view was switched to security_invoker: public.%', v_name;
    END IF;
    IF NOT has_table_privilege('authenticated', v_oid, 'SELECT')
       OR NOT has_table_privilege('service_role', v_oid, 'SELECT') THEN
      RAISE EXCEPTION 'FAIL: allowlisted SELECT lost for authenticated/service_role: public.%', v_name;
    END IF;
  END LOOP;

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
    v_oid := to_regprocedure(v_signature);
    IF v_oid IS NULL
       OR has_function_privilege('anon', v_oid, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_oid, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: target function ACL boundary is wrong: %', v_signature;
    END IF;
  END LOOP;

  -- These are the only two SECURITY DEFINER functions intentionally left
  -- executable by anon. Their implementation-level false/NULL behavior is
  -- covered by their existing focused tests; this regression checks the ACL
  -- compatibility contract without reading application rows.
  FOREACH v_signature IN ARRAY ARRAY[
    'public.get_my_matched_church_id()',
    'public.is_admin_approved(uuid)'
  ] LOOP
    v_oid := to_regprocedure(v_signature);
    IF v_oid IS NULL
       OR NOT has_function_privilege('anon', v_oid, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_oid, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: compatibility reader ACL was removed: %', v_signature;
    END IF;
  END LOOP;

  SELECT count(*)
    INTO v_sd_anon_count
  FROM pg_proc AS p
  JOIN pg_namespace AS n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.prosecdef
    AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF v_sd_anon_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: unexpected anonymous SECURITY DEFINER count after boundary: %', v_sd_anon_count;
  END IF;

  RAISE NOTICE 'PASS: 32 tables and 20 SECURITY DEFINER endpoints deny anon; 4 read sources and 2 compatibility readers remain allowlisted.';
END
$verify$;

ROLLBACK;
