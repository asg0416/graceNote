-- Enforce that a record's membership belongs to the same person.
-- Existing single-column FKs retain their deletion behavior.
BEGIN;
ALTER TABLE public.memberships ADD CONSTRAINT memberships_id_person_key UNIQUE (id, person_id);
ALTER TABLE public.prayer_entries ADD CONSTRAINT prayer_membership_person_fkey
 FOREIGN KEY (membership_id,person_id) REFERENCES public.memberships(id,person_id)
 DEFERRABLE INITIALLY DEFERRED NOT VALID;
ALTER TABLE public.attendance ADD CONSTRAINT attendance_membership_person_fkey
 FOREIGN KEY (membership_id,person_id) REFERENCES public.memberships(id,person_id)
 DEFERRABLE INITIALLY DEFERRED NOT VALID;
ALTER TABLE public.prayer_entries VALIDATE CONSTRAINT prayer_membership_person_fkey;
ALTER TABLE public.attendance VALIDATE CONSTRAINT attendance_membership_person_fkey;
COMMENT ON CONSTRAINT prayer_membership_person_fkey ON public.prayer_entries IS '기도의 소속 이력과 기록 대상이 같은 사람임을 보장한다.';
COMMENT ON CONSTRAINT attendance_membership_person_fkey ON public.attendance IS '출석의 소속 이력과 기록 대상이 같은 사람임을 보장한다.';
COMMIT;
