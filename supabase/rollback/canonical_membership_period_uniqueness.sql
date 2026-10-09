-- If future periods have been created after cutover, rollback fails atomically
-- rather than deleting or merging those periods to satisfy the old index.
BEGIN;
CREATE UNIQUE INDEX memberships_active_person_group_unique ON public.memberships USING btree(church_id,department_id,person_id,group_id) WHERE status='active' AND group_id IS NOT NULL;
CREATE UNIQUE INDEX memberships_active_person_unassigned_unique ON public.memberships USING btree(church_id,department_id,person_id) WHERE status='active' AND group_id IS NULL;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_active_group_period_no_overlap;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_active_unassigned_period_no_overlap;
COMMIT;
