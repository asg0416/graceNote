-- Synthetic rows only. Verify constraints, not privileged RPC validation.
BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
DECLARE
 c uuid:=gen_random_uuid(); d1 uuid:=gen_random_uuid(); d2 uuid:=gen_random_uuid();
 g1 uuid:=gen_random_uuid(); g2 uuid:=gen_random_uuid();
 p1 uuid:=gen_random_uuid(); p2 uuid:=gen_random_uuid();
 m1 uuid:=gen_random_uuid(); m2 uuid:=gen_random_uuid();
 w uuid:=gen_random_uuid(); batch uuid:=gen_random_uuid(); item uuid:=gen_random_uuid();
BEGIN
 INSERT INTO public.churches(id,name) VALUES(c,'Synthetic relational integrity');
 INSERT INTO public.departments(id,church_id,name) VALUES(d1,c,'Source'),(d2,c,'Destination');
 INSERT INTO public.groups(id,church_id,department_id,name) VALUES(g1,c,d1,'Source group'),(g2,c,d2,'Destination group');
 INSERT INTO public.people(id,church_id,display_name) VALUES(p1,c,'Synthetic one'),(p2,c,'Synthetic two');
 INSERT INTO public.memberships(id,person_id,church_id,department_id,group_id,role,status,starts_at)
 VALUES(m1,p1,c,d2,g2,'member','active',now()),(m2,p2,c,d2,g2,'member','active',now());
 BEGIN
  INSERT INTO public.memberships(person_id,church_id,department_id,group_id,role,status,starts_at)
  VALUES(p1,c,d1,g2,'member','inactive',now());
  RAISE EXCEPTION 'FAIL: cross-department membership accepted';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 INSERT INTO public.weeks(id,church_id,week_date) VALUES(w,c,'2026-09-06');
 BEGIN
  INSERT INTO public.weekly_joint_groups(church_id,department_id,week_id,acting_group_id,source_group_id)
  VALUES(c,d1,w,g1,g2);
  RAISE EXCEPTION 'FAIL: cross-department joint group accepted';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 INSERT INTO public.department_transfers(id,church_id,source_department_id,graduation_year)
 VALUES(batch,c,d1,2026);
 INSERT INTO public.department_transfer_members(id,transfer_id,person_id,status,destination_department_id,destination_membership_id,accepted_at)
 VALUES(item,batch,p1,'accepted',d2,m1,now());
 BEGIN
  UPDATE public.department_transfer_members SET destination_membership_id=m2 WHERE id=item;
  RAISE EXCEPTION 'FAIL: another person membership accepted';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 DELETE FROM public.memberships WHERE id=m1;
 IF NOT EXISTS(SELECT 1 FROM public.department_transfer_members WHERE id=item AND person_id=p1 AND destination_membership_id IS NULL) THEN
  RAISE EXCEPTION 'FAIL: membership removal damaged transfer person history';
 END IF;
 DELETE FROM public.groups WHERE id=g2;
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE id=m2 AND person_id=p2 AND department_id=d2 AND group_id IS NULL) THEN
  RAISE EXCEPTION 'FAIL: group removal damaged membership history';
 END IF;
 RAISE NOTICE 'PASS: wrong department/person links rejected; removal preserves person history';
END $$;
ROLLBACK;
