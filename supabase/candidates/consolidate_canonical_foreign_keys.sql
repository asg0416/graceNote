-- Preserve one REST relationship per logical link, including its historic
-- constraint name, while enforcing the person/church pair in the database.
BEGIN;
SET LOCAL lock_timeout = '5s';

ALTER TABLE public.memberships
  DROP CONSTRAINT memberships_group_id_fkey,
  DROP CONSTRAINT membership_group_church_fkey,
  ADD CONSTRAINT memberships_group_id_fkey
    FOREIGN KEY (group_id, church_id) REFERENCES public.groups(id, church_id)
    ON DELETE SET NULL (group_id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.memberships
  DROP CONSTRAINT memberships_department_id_fkey,
  DROP CONSTRAINT membership_department_church_fkey,
  ADD CONSTRAINT memberships_department_id_fkey
    FOREIGN KEY (department_id, church_id) REFERENCES public.departments(id, church_id)
    ON DELETE SET NULL (department_id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.member_directory
  DROP CONSTRAINT member_directory_department_id_fkey,
  DROP CONSTRAINT directory_department_church_fkey,
  ADD CONSTRAINT member_directory_department_id_fkey
    FOREIGN KEY (department_id, church_id) REFERENCES public.departments(id, church_id)
    ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.attendance
  DROP CONSTRAINT attendance_membership_id_fkey,
  DROP CONSTRAINT attendance_membership_person_fkey,
  ADD CONSTRAINT attendance_membership_id_fkey
    FOREIGN KEY (membership_id, person_id) REFERENCES public.memberships(id, person_id)
    ON DELETE SET NULL (membership_id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.prayer_entries
  DROP CONSTRAINT prayer_entries_membership_id_fkey,
  DROP CONSTRAINT prayer_membership_person_fkey,
  ADD CONSTRAINT prayer_entries_membership_id_fkey
    FOREIGN KEY (membership_id, person_id) REFERENCES public.memberships(id, person_id)
    ON DELETE SET NULL (membership_id) DEFERRABLE INITIALLY DEFERRED;

NOTIFY pgrst, 'reload schema';
COMMIT;
