--
-- PostgreSQL database dump
--


-- Dumped from database version 17.6
-- Dumped by pg_dump version 17.6

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: group_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.group_members (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    group_id uuid,
    profile_id uuid,
    role_in_group text DEFAULT 'member'::text,
    is_active boolean DEFAULT true,
    joined_at timestamp with time zone DEFAULT now(),
    member_directory_id uuid,
    CONSTRAINT group_members_role_in_group_check CHECK ((role_in_group = ANY (ARRAY['leader'::text, 'member'::text])))
);

ALTER TABLE ONLY public.group_members REPLICA IDENTITY FULL;


--
-- Name: TABLE group_members; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.group_members IS '[호환 구조] 기존 조원 연결. 레거시 조·계정·명부 연결. 현행 memberships 동기화와 일부 앱 경로가 의존한다. 즉시 삭제 금지.';


--
-- Name: COLUMN group_members.member_directory_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.group_members.member_directory_id IS '기존 명부 연결. 현재 FK 미설정 및 고아 연결 7건의 이력 영향 분석이 필요하다.';


--
-- Name: group_members group_members_group_id_member_directory_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.group_members
    ADD CONSTRAINT group_members_group_id_member_directory_id_key UNIQUE (group_id, member_directory_id);


--
-- Name: group_members group_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.group_members
    ADD CONSTRAINT group_members_pkey PRIMARY KEY (id);


--
-- Name: group_members account_erasure_write_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER account_erasure_write_guard BEFORE INSERT OR DELETE OR UPDATE ON public.group_members FOR EACH ROW EXECUTE FUNCTION private.guard_erasing_actor();


--
-- Name: group_members phase2_group_members_delete_sync; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER phase2_group_members_delete_sync BEFORE DELETE ON public.group_members FOR EACH ROW EXECUTE FUNCTION public.phase2_end_membership_on_group_member_delete();


--
-- Name: group_members phase2_group_members_sync; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER phase2_group_members_sync AFTER INSERT OR UPDATE OF group_id, profile_id, member_directory_id, role_in_group, is_active ON public.group_members FOR EACH ROW EXECUTE FUNCTION public.phase2_sync_group_member();


--
-- Name: group_members zz_guard_group_member_authority; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER zz_guard_group_member_authority BEFORE INSERT OR UPDATE ON public.group_members FOR EACH ROW EXECUTE FUNCTION public.guard_group_member_authority();


--
-- Name: group_members zz_guard_group_member_directory_reference; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER zz_guard_group_member_directory_reference BEFORE INSERT OR UPDATE ON public.group_members FOR EACH ROW EXECUTE FUNCTION public.guard_group_member_directory_reference();


--
-- Name: group_members group_members_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.group_members
    ADD CONSTRAINT group_members_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.groups(id) ON DELETE CASCADE;


--
-- Name: group_members group_members_member_directory_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.group_members
    ADD CONSTRAINT group_members_member_directory_id_fkey FOREIGN KEY (member_directory_id) REFERENCES public.member_directory(id) ON DELETE SET NULL;


--
-- Name: group_members group_members_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.group_members
    ADD CONSTRAINT group_members_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: group_members Account erasure access guard; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Account erasure access guard" ON public.group_members AS RESTRICTIVE TO authenticated USING (( SELECT public.account_access_allowed() AS account_access_allowed)) WITH CHECK (( SELECT public.account_access_allowed() AS account_access_allowed));


--
-- Name: group_members Membership admin manage; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Membership admin manage" ON public.group_members TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.groups gma_g
  WHERE ((gma_g.id = group_members.group_id) AND (public.is_admin_approved(gma_g.church_id) OR public.check_is_master()))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.groups gma_g
  WHERE ((gma_g.id = group_members.group_id) AND (public.is_admin_approved(gma_g.church_id) OR public.check_is_master())))));


--
-- Name: group_members Membership church isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Membership church isolation" ON public.group_members FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.groups g
  WHERE ((g.id = group_members.group_id) AND ((g.church_id = public.get_my_church_id()) OR public.check_is_master())))));


--
-- Name: group_members Membership claim and manage; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Membership claim and manage" ON public.group_members TO authenticated USING (((profile_id = auth.uid()) OR ((profile_id IS NULL) AND (member_directory_id IN ( SELECT md.id
   FROM (public.member_directory md
     JOIN public.profiles p ON ((md.person_id = p.person_id)))
  WHERE (p.id = auth.uid())))) OR public.check_is_master())) WITH CHECK (((profile_id = auth.uid()) OR public.check_is_master()));


--
-- Name: group_members Membership self manage; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Membership self manage" ON public.group_members TO authenticated USING (((profile_id = auth.uid()) OR public.check_is_master())) WITH CHECK (((profile_id = auth.uid()) OR public.check_is_master()));


--
-- Name: group_members; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.group_members ENABLE ROW LEVEL SECURITY;

--
-- Name: TABLE group_members; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.group_members TO anon;
GRANT ALL ON TABLE public.group_members TO authenticated;
GRANT ALL ON TABLE public.group_members TO service_role;


--
-- PostgreSQL database dump complete
--


