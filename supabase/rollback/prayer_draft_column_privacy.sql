-- Restore the pre-cutover SELECT grants. Use only with the old client rollback.
BEGIN;
REVOKE SELECT(id,week_id,group_id,author_id,member_id,content,ai_refined_content,status,
  is_refining,created_at,updated_at,directory_member_id,together_count,first_published_at,
  person_id,membership_id,recorded_group_id,recorded_department_id,weekly_joint_group_id)
ON public.prayer_entries FROM authenticated;
GRANT SELECT ON public.prayer_entries TO anon,authenticated;
COMMIT;
