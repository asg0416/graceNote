BEGIN;
ALTER TABLE public.member_directory DROP CONSTRAINT directory_department_church_fkey;
ALTER TABLE public.memberships DROP CONSTRAINT membership_group_church_fkey;
ALTER TABLE public.memberships DROP CONSTRAINT membership_department_church_fkey;
ALTER TABLE public.groups DROP CONSTRAINT groups_id_church_key;
ALTER TABLE public.departments DROP CONSTRAINT departments_id_church_key;
COMMIT;
