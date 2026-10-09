BEGIN;
-- Service claims are used only for synthetic fixture setup and RPC execution.
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

INSERT INTO public.churches (id, name) VALUES
  ('fdb10000-0000-0000-0000-000000000001', 'Synthetic writer church');

INSERT INTO public.departments (id, church_id, name) VALUES
  ('fdb20000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic writer department A'),
  ('fdb20000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic writer department B');

INSERT INTO public.groups (id, church_id, department_id, name) VALUES
  ('fdb30000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'Writer A'),
  ('fdb30000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000002', 'Writer B');

INSERT INTO public.people(id,church_id,display_name) VALUES('fdb40000-0000-0000-0000-000000000001','fdb10000-0000-0000-0000-000000000001','Synthetic source person');
INSERT INTO public.member_directory (
  id,
  church_id,
  department_id,
  full_name,
  group_name,
  role_in_group,
  family_name,
  spouse_name,
  children_info,
  notes,
  person_id,
  is_active
) VALUES
  (
    'fdb50000-0000-0000-0000-000000000001',
    'fdb10000-0000-0000-0000-000000000001',
    'fdb20000-0000-0000-0000-000000000001',
    'Synthetic source person A',
    'Writer A',
    'member',
    'Projection family A',
    'Projection spouse A',
    'Projection children A',
    'Projection note A',
    'fdb40000-0000-0000-0000-000000000001',
    true
  ),
  (
    'fdb50000-0000-0000-0000-000000000002',
    'fdb10000-0000-0000-0000-000000000001',
    'fdb20000-0000-0000-0000-000000000002',
    'Synthetic source person B',
    'Writer B',
    'member',
    'Projection family B',
    'Projection spouse B',
    'Projection children B',
    'Projection note B',
    'fdb40000-0000-0000-0000-000000000001',
    true
  );

UPDATE public.member_directory SET full_name='Synthetic shared name',notes='Changed only A',spouse_name='Changed A spouse',children_info='Changed A children' WHERE id='fdb50000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.member_directory WHERE id='fdb50000-0000-0000-0000-000000000002' AND full_name='Synthetic shared name' AND notes='Projection note B' AND spouse_name='Projection spouse B' AND children_info='Projection children B') THEN
  RAISE EXCEPTION 'Department A details overwrote department B'; END IF;
 RAISE NOTICE 'PASS: shared identity updates without crossing department detail boundaries';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
