-- Intake is separate from irreversible erasure; no automatic completion or mail.
BEGIN;
CREATE TABLE IF NOT EXISTS public.account_deletion_requests (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
 status text NOT NULL DEFAULT 'requested' CHECK(status IN ('requested','needs_handoff','processing','completed','cancelled')),
 requested_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 completed_at timestamptz,
 CHECK((status='completed') = (completed_at IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS account_deletion_one_open ON public.account_deletion_requests(user_id)
 WHERE status IN ('requested','needs_handoff','processing');
CREATE INDEX IF NOT EXISTS account_deletion_user_history ON public.account_deletion_requests(user_id,requested_at DESC);
ALTER TABLE public.account_deletion_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.account_deletion_requests FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.account_deletion_requests TO authenticated;
DROP POLICY IF EXISTS "Own deletion request" ON public.account_deletion_requests;
CREATE POLICY "Own deletion request" ON public.account_deletion_requests FOR SELECT TO authenticated USING(user_id=(select auth.uid()));
COMMENT ON TABLE public.account_deletion_requests IS '[계정] 본인 탈퇴 요청과 진행 상태. 신청은 삭제 완료가 아님. 관리자 권한 이관 필요 여부와 무관하게 접수. 이름·전화·이메일·자유 입력 사유를 복제하지 않음.';

CREATE OR REPLACE FUNCTION public.request_account_deletion(p_confirm boolean)
RETURNS public.account_deletion_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE saved public.account_deletion_requests; needs_handoff boolean;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 -- Serialize repeated requests and cancellation for this account.
 PERFORM 1 FROM auth.users WHERE id=auth.uid() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 IF p_confirm IS DISTINCT FROM true THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Explicit confirmation required.'; END IF;
 SELECT * INTO saved FROM public.account_deletion_requests WHERE user_id=auth.uid() AND status IN ('requested','needs_handoff','processing');
 IF FOUND THEN RETURN saved; END IF;
 SELECT coalesce(is_master,false) OR role::text IN ('admin','master') INTO needs_handoff FROM public.profiles WHERE id=auth.uid();
 INSERT INTO public.account_deletion_requests(user_id,status) VALUES(auth.uid(),CASE WHEN coalesce(needs_handoff,false) THEN 'needs_handoff' ELSE 'requested' END) RETURNING * INTO saved;
 RETURN saved;
END;
$function$;
CREATE OR REPLACE FUNCTION public.cancel_account_deletion(p_request_id uuid)
RETURNS public.account_deletion_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE saved public.account_deletion_requests;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 PERFORM 1 FROM auth.users WHERE id=auth.uid() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 UPDATE public.account_deletion_requests SET status='cancelled',updated_at=clock_timestamp()
 WHERE id=p_request_id AND user_id=auth.uid() AND status IN ('requested','needs_handoff') RETURNING * INTO saved;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Request cannot be cancelled.'; END IF;
 RETURN saved;
END;
$function$;
REVOKE ALL ON FUNCTION public.request_account_deletion(boolean),public.cancel_account_deletion(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.request_account_deletion(boolean),public.cancel_account_deletion(uuid) TO authenticated;
COMMIT;
