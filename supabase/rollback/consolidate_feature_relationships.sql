BEGIN;
ALTER TABLE public.weekly_joint_groups RENAME CONSTRAINT weekly_joint_groups_acting_group_id_fkey TO weekly_joint_groups_acting_group_church_fkey;
ALTER TABLE public.weekly_joint_groups RENAME CONSTRAINT weekly_joint_groups_source_group_id_fkey TO weekly_joint_groups_source_group_church_fkey;
ALTER TABLE public.weekly_joint_groups RENAME CONSTRAINT weekly_joint_groups_department_id_fkey TO weekly_joint_groups_department_church_fkey;
ALTER TABLE public.weekly_joint_groups
 ADD CONSTRAINT weekly_joint_groups_acting_group_id_fkey FOREIGN KEY(acting_group_id) REFERENCES public.groups(id) ON DELETE CASCADE,
 ADD CONSTRAINT weekly_joint_groups_source_group_id_fkey FOREIGN KEY(source_group_id) REFERENCES public.groups(id) ON DELETE CASCADE,
 ADD CONSTRAINT weekly_joint_groups_department_id_fkey FOREIGN KEY(department_id) REFERENCES public.departments(id) ON DELETE CASCADE,
 ADD CONSTRAINT weekly_joint_groups_pair_once UNIQUE(week_id,acting_group_id,source_group_id);
ALTER TABLE public.department_transfers
 DROP CONSTRAINT department_transfers_source_department_id_fkey,
 ADD CONSTRAINT department_transfers_source_department_id_fkey FOREIGN KEY(source_department_id) REFERENCES public.departments(id) ON DELETE RESTRICT,
 ADD CONSTRAINT department_transfers_handoff_source_same_church FOREIGN KEY(source_department_id,church_id) REFERENCES public.departments(id,church_id) DEFERRABLE INITIALLY DEFERRED;
NOTIFY pgrst, 'reload schema';
COMMIT;
