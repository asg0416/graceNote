-- Preserve reviewed DEV API execution boundaries when replaying from the original backup.
-- Public wrappers retain authenticated access; unchecked/batch internals do not.
BEGIN;
REVOKE EXECUTE ON FUNCTION public.can_manage_group_week_record_submission(p_group_id uuid, p_week_id uuid, p_church_id uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_manage_group_week_record_submission(p_group_id uuid, p_week_id uuid, p_church_id uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.delete_pending_regrouping_season(p_season_id uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_pending_regrouping_season(p_season_id uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.ensure_current_week_exists_for_active_churches(p_week_date date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.move_member_directory_to_group(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.move_member_directory_to_group(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.move_member_directory_to_group_unchecked(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.repair_applied_regrouping_live_state(p_season_id uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.repair_applied_regrouping_live_state(p_season_id uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.save_regrouping_memberships_unchecked(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.save_regrouping_memberships_unchecked(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.upsert_member_person_membership(p_member_directory_id uuid, p_church_id uuid, p_department_id uuid, p_full_name text, p_phone text, p_group_name text, p_role_in_group text, p_family_name text, p_spouse_name text, p_children_info text, p_birth_date date, p_wedding_anniversary date, p_notes text, p_avatar_url text, p_profile_id uuid, p_person_id uuid, p_is_active boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsert_member_person_membership(p_member_directory_id uuid, p_church_id uuid, p_department_id uuid, p_full_name text, p_phone text, p_group_name text, p_role_in_group text, p_family_name text, p_spouse_name text, p_children_info text, p_birth_date date, p_wedding_anniversary date, p_notes text, p_avatar_url text, p_profile_id uuid, p_person_id uuid, p_is_active boolean) TO authenticated;
COMMIT;
