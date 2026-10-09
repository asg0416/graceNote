-- Exact inverse for supabase/candidates/anon_public_access_boundary.sql.
--
-- The local pg_catalog snapshot used for this bounded change showed:
--   * each of the 32 denied base tables had anon=arwdDxtm and no PUBLIC ACL;
--   * app_config had anon=arwdDxtm and no PUBLIC ACL;
--   * each targeted SECURITY DEFINER function had anon=EXECUTE;
--   * 18 targeted functions also had PUBLIC=EXECUTE;
--   * authenticated and service_role retained their explicit grants.
--
-- Curated onboarding views and service_policy_versions are not changed by the
-- candidate and therefore are not touched by this rollback.

BEGIN;

DO $guard$
DECLARE
  v_name text;
  v_signature text;
  v_oid oid;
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
    v_oid := to_regclass(format('public.%I', v_name));
    IF v_oid IS NULL OR has_table_privilege('anon', v_oid, 'SELECT') THEN
      RAISE EXCEPTION 'Rollback guard: candidate state is not present for public.%', v_name;
    END IF;
  END LOOP;

  IF NOT has_table_privilege('anon', 'public.app_config', 'SELECT')
     OR has_table_privilege('anon', 'public.app_config', 'INSERT')
     OR has_table_privilege('anon', 'public.app_config', 'UPDATE') THEN
    RAISE EXCEPTION 'Rollback guard: app_config is not in the candidate state';
  END IF;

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
    IF v_oid IS NULL OR has_function_privilege('anon', v_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'Rollback guard: function is not in the candidate state: %', v_signature;
    END IF;
  END LOOP;
END
$guard$;

DO $restore_tables$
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
    EXECUTE format('GRANT ALL ON TABLE public.%I TO anon', v_name);
  END LOOP;
END
$restore_tables$;

GRANT ALL ON TABLE public.app_config TO anon;

DO $restore_functions$
DECLARE
  v_signature text;
BEGIN
  -- Every targeted function had an explicit anon EXECUTE in the local ACL.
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
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon', v_signature);
  END LOOP;

  -- The following 18 functions had PUBLIC=EXECUTE in the captured ACL.
  FOREACH v_signature IN ARRAY ARRAY[
    'public.apply_regrouping_season(uuid)',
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
    'public.register_current_regrouping_season(uuid,uuid,text,date,date)',
    'public.register_current_regrouping_season(uuid,uuid,text,date)',
    'public.save_regrouping_season_draft(uuid,jsonb,jsonb)',
    'public.sync_current_regrouping_season_plan_from_live(uuid)',
    'public.update_current_regrouping_group_periods(uuid,jsonb)',
    'public.update_regrouping_season(uuid,text,date,date)',
    'public.update_regrouping_season(uuid,text,date)'
  ] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC', v_signature);
  END LOOP;
END
$restore_functions$;

COMMIT;
