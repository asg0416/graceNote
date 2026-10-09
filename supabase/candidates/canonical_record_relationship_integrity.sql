-- Strengthen existing relationships without duplicating application data.
BEGIN;
ALTER TABLE public.groups ADD CONSTRAINT groups_id_church_department_key UNIQUE(id,church_id,department_id);
ALTER TABLE public.memberships DROP CONSTRAINT memberships_group_id_fkey;
ALTER TABLE public.memberships ADD CONSTRAINT memberships_group_id_fkey
 FOREIGN KEY(group_id,church_id,department_id) REFERENCES public.groups(id,church_id,department_id)
 ON DELETE SET NULL(group_id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE public.weekly_joint_groups DROP CONSTRAINT weekly_joint_groups_acting_group_id_fkey,
 DROP CONSTRAINT weekly_joint_groups_source_group_id_fkey;
ALTER TABLE public.weekly_joint_groups ADD CONSTRAINT weekly_joint_groups_acting_group_id_fkey
 FOREIGN KEY(acting_group_id,church_id,department_id) REFERENCES public.groups(id,church_id,department_id) ON DELETE CASCADE,
 ADD CONSTRAINT weekly_joint_groups_source_group_id_fkey
 FOREIGN KEY(source_group_id,church_id,department_id) REFERENCES public.groups(id,church_id,department_id) ON DELETE CASCADE;
ALTER TABLE public.groups DROP CONSTRAINT groups_id_church_key;
ALTER TABLE public.department_transfer_members DROP CONSTRAINT department_transfer_members_destination_membership_id_fkey;
ALTER TABLE public.department_transfer_members ADD CONSTRAINT department_transfer_members_destination_membership_id_fkey
 FOREIGN KEY(destination_membership_id,person_id) REFERENCES public.memberships(id,person_id)
 ON DELETE SET NULL(destination_membership_id) DEFERRABLE INITIALLY DEFERRED;
COMMIT;
