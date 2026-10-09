-- IDs alone cannot guarantee that a department/group belongs to a membership's church.
BEGIN;
ALTER TABLE public.departments ADD CONSTRAINT departments_id_church_key UNIQUE(id,church_id);
ALTER TABLE public.groups ADD CONSTRAINT groups_id_church_key UNIQUE(id,church_id);
ALTER TABLE public.memberships ADD CONSTRAINT membership_department_church_fkey
 FOREIGN KEY(department_id,church_id) REFERENCES public.departments(id,church_id)
 DEFERRABLE INITIALLY DEFERRED NOT VALID;
ALTER TABLE public.memberships ADD CONSTRAINT membership_group_church_fkey
 FOREIGN KEY(group_id,church_id) REFERENCES public.groups(id,church_id)
 DEFERRABLE INITIALLY DEFERRED NOT VALID;
ALTER TABLE public.member_directory ADD CONSTRAINT directory_department_church_fkey
 FOREIGN KEY(department_id,church_id) REFERENCES public.departments(id,church_id)
 DEFERRABLE INITIALLY DEFERRED NOT VALID;
ALTER TABLE public.memberships VALIDATE CONSTRAINT membership_department_church_fkey;
ALTER TABLE public.memberships VALIDATE CONSTRAINT membership_group_church_fkey;
ALTER TABLE public.member_directory VALIDATE CONSTRAINT directory_department_church_fkey;
COMMIT;
