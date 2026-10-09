BEGIN;
DO $$
DECLARE m record; other_church uuid; rejected boolean:=false;
BEGIN
 SELECT id,church_id INTO m FROM public.memberships WHERE department_id IS NOT NULL LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'Fixture membership required'; END IF;
 SELECT id INTO other_church FROM public.churches WHERE id<>m.church_id LIMIT 1;
 IF other_church IS NULL THEN RAISE EXCEPTION 'Second fixture church required'; END IF;
 BEGIN
  UPDATE public.memberships SET church_id=other_church WHERE id=m.id;
  SET CONSTRAINTS memberships_department_id_fkey IMMEDIATE;
 EXCEPTION WHEN foreign_key_violation THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Cross-church department accepted'; END IF;
END $$;
ROLLBACK;
