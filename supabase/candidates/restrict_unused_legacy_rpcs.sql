-- DEV/local only until the complete deployment review. Preserve signatures and data.
-- No callers in current Flutter, admin, Edge Functions, DB routines or triggers.
-- These legacy SECURITY DEFINER endpoints lack caller authorization.
BEGIN;
REVOKE EXECUTE ON FUNCTION public.cleanup_orphaned_users() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.regroup_members(uuid[], uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.increment_together_count(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.decrement_together_count(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_orphaned_users() TO service_role;
GRANT EXECUTE ON FUNCTION public.regroup_members(uuid[], uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.increment_together_count(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.decrement_together_count(uuid) TO service_role;
COMMENT ON FUNCTION public.cleanup_orphaned_users() IS '[레거시 관리 전용] 미완료 계정 정리. 앱에서 사용하지 않음. 직접 사용자 호출 금지. 계정 탈퇴 기능으로 사용하지 말 것.';
COMMENT ON FUNCTION public.regroup_members(uuid[], uuid) IS '[레거시 관리 전용] 이전 명부·조원 직접 이동. 현행 시즌 적용 경로와 다름. 앱에서 호출하지 말 것.';
COMMENT ON FUNCTION public.increment_together_count(uuid) IS '[레거시 관리 전용] 기도 공감 수 직접 증가. 현행 prayer_interactions 저장과 트리거 경로를 사용할 것.';
COMMENT ON FUNCTION public.decrement_together_count(uuid) IS '[레거시 관리 전용] 기도 공감 수 직접 감소. 현행 prayer_interactions 저장과 트리거 경로를 사용할 것.';
COMMIT;
