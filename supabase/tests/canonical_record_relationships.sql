BEGIN;
DO $$
DECLARE r record; other_person uuid; rejected boolean;
BEGIN
 FOR r IN SELECT 'prayer_entries'::text AS tbl,id,person_id FROM public.prayer_entries WHERE membership_id IS NOT NULL LIMIT 1 LOOP
  SELECT id INTO other_person FROM public.people WHERE id<>r.person_id LIMIT 1;
  IF other_person IS NULL THEN RAISE EXCEPTION 'Need at least two fixture people'; END IF;
  rejected:=false;
  BEGIN
   UPDATE public.prayer_entries SET person_id=other_person WHERE id=r.id;
   SET CONSTRAINTS prayer_entries_membership_id_fkey IMMEDIATE;
  EXCEPTION WHEN foreign_key_violation THEN rejected:=true;
  END;
  IF NOT rejected THEN RAISE EXCEPTION 'Mismatched prayer person accepted'; END IF;
 END LOOP;
 FOR r IN SELECT id,person_id FROM public.attendance WHERE membership_id IS NOT NULL LIMIT 1 LOOP
  SELECT id INTO other_person FROM public.people WHERE id<>r.person_id LIMIT 1;
  rejected:=false;
  BEGIN
   UPDATE public.attendance SET person_id=other_person WHERE id=r.id;
   SET CONSTRAINTS attendance_membership_id_fkey IMMEDIATE;
  EXCEPTION WHEN foreign_key_violation THEN rejected:=true;
  END;
  IF NOT rejected THEN RAISE EXCEPTION 'Mismatched attendance person accepted'; END IF;
 END LOOP;
END $$;
ROLLBACK;
