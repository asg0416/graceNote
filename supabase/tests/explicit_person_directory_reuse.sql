\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES ('af300000-0000-0000-0000-000000000001','Synthetic identity church');
INSERT INTO public.departments(id,church_id,name) VALUES
 ('af400000-0000-0000-0000-000000000001','af300000-0000-0000-0000-000000000001','Synthetic identity department');
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$ DECLARE first_row public.member_directory; second_row public.member_directory; saved public.member_directory; BEGIN
 SELECT * INTO first_row FROM public.upsert_member_person_membership(
  p_church_id=>'af300000-0000-0000-0000-000000000001',p_department_id=>'af400000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic same name',p_notes=>'First independent person');
 SELECT * INTO second_row FROM public.upsert_member_person_membership(
  p_church_id=>'af300000-0000-0000-0000-000000000001',p_department_id=>'af400000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic same name',p_notes=>'Second independent person');
 IF first_row.id=second_row.id OR first_row.person_id=second_row.person_id THEN
  RAISE EXCEPTION 'FAIL: same name with no phone merged independent people'; END IF;
 IF (SELECT notes FROM public.member_directory WHERE id=first_row.id) IS DISTINCT FROM 'First independent person' THEN
  RAISE EXCEPTION 'FAIL: duplicate name overwrote first person'; END IF;
 SELECT * INTO saved FROM public.upsert_member_person_membership(
  p_church_id=>'af300000-0000-0000-0000-000000000001',p_department_id=>'af400000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic same name',p_person_id=>first_row.person_id,p_notes=>'Explicit update');
 IF saved.id IS DISTINCT FROM first_row.id OR saved.person_id IS DISTINCT FROM first_row.person_id THEN
  RAISE EXCEPTION 'FAIL: explicit identity failed to reuse its directory'; END IF;
 RAISE NOTICE 'PASS: independent homonyms preserved; explicit person reuses only its own directory';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
