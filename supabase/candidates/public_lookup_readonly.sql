-- Public onboarding projections are read-only; preserve their narrow SELECT contract.
BEGIN;
REVOKE ALL ON TABLE public.public_church_list,public.public_department_list FROM PUBLIC,anon,authenticated;
-- Column grants survive table-level REVOKE, so explicitly remove each writable column grant.
REVOKE INSERT(id,name),UPDATE(id,name),REFERENCES(id,name) ON public.public_church_list FROM PUBLIC,anon,authenticated;
REVOKE INSERT(id,church_id,name),UPDATE(id,church_id,name),REFERENCES(id,church_id,name) ON public.public_department_list FROM PUBLIC,anon,authenticated;
GRANT SELECT ON TABLE public.public_church_list,public.public_department_list TO anon,authenticated;
COMMENT ON VIEW public.public_church_list IS '가입용 공개 읽기 전용 목록: 교회 ID·이름만 공개. 쓰기는 원본 테이블의 관리자 RLS 경로 사용.';
COMMENT ON VIEW public.public_department_list IS '가입용 공개 읽기 전용 목록: 활성 부서 ID·교회 ID·이름만 공개. 쓰기는 원본 테이블의 관리자 RLS 경로 사용.';
COMMIT;
