-- Restore the previously verified FK definitions, without touching rows.
BEGIN;
ALTER TABLE public.attendance DROP CONSTRAINT attendance_membership_id_fkey;
ALTER TABLE public.attendance ADD CONSTRAINT attendance_membership_id_fkey FOREIGN KEY (membership_id) REFERENCES memberships(id) ON DELETE SET NULL;
ALTER TABLE public.attendance ADD CONSTRAINT attendance_membership_person_fkey FOREIGN KEY (membership_id, person_id) REFERENCES memberships(id, person_id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE public.member_directory DROP CONSTRAINT member_directory_department_id_fkey;
ALTER TABLE public.member_directory ADD CONSTRAINT directory_department_church_fkey FOREIGN KEY (department_id, church_id) REFERENCES departments(id, church_id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE public.member_directory ADD CONSTRAINT member_directory_department_id_fkey FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_group_id_fkey;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_department_id_fkey;
ALTER TABLE public.memberships ADD CONSTRAINT membership_department_church_fkey FOREIGN KEY (department_id, church_id) REFERENCES departments(id, church_id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE public.memberships ADD CONSTRAINT membership_group_church_fkey FOREIGN KEY (group_id, church_id) REFERENCES groups(id, church_id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE public.memberships ADD CONSTRAINT memberships_department_id_fkey FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE SET NULL;
ALTER TABLE public.memberships ADD CONSTRAINT memberships_group_id_fkey FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE SET NULL;
ALTER TABLE public.prayer_entries DROP CONSTRAINT prayer_entries_membership_id_fkey;
ALTER TABLE public.prayer_entries ADD CONSTRAINT prayer_entries_membership_id_fkey FOREIGN KEY (membership_id) REFERENCES memberships(id) ON DELETE SET NULL;
ALTER TABLE public.prayer_entries ADD CONSTRAINT prayer_membership_person_fkey FOREIGN KEY (membership_id, person_id) REFERENCES memberships(id, person_id) DEFERRABLE INITIALLY DEFERRED;
NOTIFY pgrst, 'reload schema';
COMMIT;
