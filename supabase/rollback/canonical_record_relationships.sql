BEGIN;
ALTER TABLE public.prayer_entries DROP CONSTRAINT prayer_membership_person_fkey;
ALTER TABLE public.attendance DROP CONSTRAINT attendance_membership_person_fkey;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_id_person_key;
COMMIT;
