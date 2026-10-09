-- The same person may have consecutive periods in the same group, but never
-- overlapping active periods. This permits a future role change without
-- changing today's role or rewriting historical membership rows.
BEGIN;
SET LOCAL search_path = public, extensions, pg_catalog;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_extension WHERE extname='btree_gist') THEN
 RAISE EXCEPTION 'btree_gist is required'; END IF;
END $$;
ALTER TABLE public.memberships ADD CONSTRAINT memberships_active_group_period_no_overlap
 EXCLUDE USING gist (
 church_id WITH =, department_id WITH =, person_id WITH =, group_id WITH =,
 tstzrange(starts_at,ends_at,'[)') WITH &&
 ) WHERE (status='active' AND group_id IS NOT NULL);
ALTER TABLE public.memberships ADD CONSTRAINT memberships_active_unassigned_period_no_overlap
 EXCLUDE USING gist (
 church_id WITH =, department_id WITH =, person_id WITH =,
 tstzrange(starts_at,ends_at,'[)') WITH &&
 ) WHERE (status='active' AND group_id IS NULL);
DROP INDEX public.memberships_active_person_group_unique;
DROP INDEX public.memberships_active_person_unassigned_unique;
COMMENT ON CONSTRAINT memberships_active_group_period_no_overlap ON public.memberships IS '같은 사람의 같은 조 활성 기간은 겹칠 수 없다. 연속된 과거·현재·미래 역할 기간은 별도로 보존한다.';
COMMENT ON CONSTRAINT memberships_active_unassigned_period_no_overlap ON public.memberships IS '같은 사람의 같은 부서 미편성 활성 기간은 겹칠 수 없다.';
COMMIT;
