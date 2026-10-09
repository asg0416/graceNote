-- Installation rollback; refuses missing parents or incompatible newer data.
BEGIN;
CREATE OR REPLACE FUNCTION public.guard_group_member_authority()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_sensitive boolean;
  v_old_allowed boolean := true;
  v_new_allowed boolean;
BEGIN
  IF coalesce(auth.role(), '') <> 'authenticated' THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    v_sensitive := coalesce(NEW.role_in_group, 'member') <> 'member';
  ELSE
    v_sensitive := NEW.role_in_group IS DISTINCT FROM OLD.role_in_group
      OR NEW.group_id IS DISTINCT FROM OLD.group_id
      OR NEW.member_directory_id IS DISTINCT FROM OLD.member_directory_id
      OR (NEW.is_active = true AND OLD.is_active IS DISTINCT FROM true AND NEW.role_in_group <> 'member');
    SELECT coalesce(public.check_group_leader_permission(g.church_id, g.department_id, g.name), false)
      INTO v_old_allowed FROM public.groups g WHERE g.id = OLD.group_id;
  END IF;
  IF v_sensitive THEN
    SELECT coalesce(public.check_group_leader_permission(g.church_id, g.department_id, g.name), false)
      INTO v_new_allowed FROM public.groups g WHERE g.id = NEW.group_id;
    IF NOT coalesce(v_old_allowed, false) OR NOT coalesce(v_new_allowed, false) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Group authority cannot be changed outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_group_member_directory_reference()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.member_directory_id IS NOT NULL
     AND NEW.member_directory_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.member_directory WHERE id=OLD.member_directory_id) THEN
    NEW.is_active := false;
  END IF;
  IF NEW.member_directory_id IS NOT NULL AND (
    TG_OP = 'INSERT' OR NEW.member_directory_id IS DISTINCT FROM OLD.member_directory_id
  ) AND NOT EXISTS (
    SELECT 1 FROM public.member_directory WHERE id=NEW.member_directory_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE='23503', MESSAGE='The member directory reference does not exist or is not accessible.';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.phase2_end_membership_on_group_member_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE public.memberships
  SET status = 'ended',
      ends_at = COALESCE(ends_at, now()),
      updated_at = now()
  WHERE legacy_group_member_id = OLD.id;

  RETURN OLD;
END;
$function$;

CREATE OR REPLACE FUNCTION public.phase2_sync_group_member()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_group record;
  v_directory public.member_directory%rowtype;
  v_person_id uuid;
  v_profile_person_id uuid;
  v_profile_full_name text;
  v_profile_phone text;
  v_display_name text;
  v_legacy_member_directory_id uuid;
  v_status text;
  v_ends_at timestamptz;
begin
  if TG_OP='UPDATE' and OLD.is_active is not false and NEW.is_active=false
     and (to_jsonb(NEW)-'is_active'-'updated_at')=(to_jsonb(OLD)-'is_active'-'updated_at')
     and exists(select 1 from public.memberships m join public.groups g on g.id=NEW.group_id
       where m.legacy_group_member_id=NEW.id and m.group_id=g.id
         and m.church_id=g.church_id and m.department_id is not distinct from g.department_id
         and (coalesce(auth.role(),'')='service_role' or (auth.uid() is not null and
           coalesce(public.check_group_leader_permission(g.church_id,g.department_id,g.name),false)))) then
    update public.memberships set status='inactive',ends_at=coalesce(ends_at,now()),updated_at=now()
      where legacy_group_member_id=NEW.id and status='active';
    return NEW;
  end if;

  -- A detached, already-ended legacy row must not recreate or reassign a person.
  if TG_OP = 'UPDATE'
     and new.member_directory_id is null and new.is_active = false
     and exists (
       select 1 from public.memberships m
       where m.legacy_group_member_id = new.id and m.status = 'ended'
         and m.ends_at is not null
     ) then
    return new;
  end if;

  -- FK detachment of a deleted directory ends the membership without resolving
  -- identity again from a missing legacy row.
  if TG_OP = 'UPDATE' and old.member_directory_id is not null
     and new.member_directory_id is null and new.is_active = false
     and exists (select 1 from public.memberships where legacy_group_member_id=new.id) then
    update public.memberships set status='ended', ends_at=coalesce(ends_at, now()), updated_at=now()
    where legacy_group_member_id=new.id and status <> 'ended';
    return new;
  end if;

  select id, church_id, department_id
  into v_group
  from public.groups
  where id = new.group_id;

  if v_group.id is null or v_group.church_id is null then
    return new;
  end if;

  if new.member_directory_id is not null then
    select *
    into v_directory
    from public.member_directory
    where id = new.member_directory_id;
  end if;

  if new.profile_id is not null then
    select person_id, full_name, phone
    into v_profile_person_id, v_profile_full_name, v_profile_phone
    from public.profiles
    where id = new.profile_id;
  end if;

  v_display_name := coalesce(
    v_directory.full_name,
    v_profile_full_name,
    '[legacy missing member_directory]'
  );
  v_legacy_member_directory_id := v_directory.id;
  v_status := case
    when coalesce(new.is_active, true)
      and (new.member_directory_id is null or v_directory.id is not null) then 'active'
    when new.member_directory_id is not null and v_directory.id is null then 'ended'
    else 'inactive'
  end;
  v_ends_at := case
    when v_status = 'active' then null
    else now()
  end;

  v_person_id := public.phase2_upsert_person(
    v_group.church_id,
    coalesce(v_directory.person_id, v_profile_person_id),
    new.profile_id,
    new.member_directory_id,
    v_display_name,
    coalesce(v_directory.phone, v_profile_phone)
  );

  if v_status = 'active' then
    update public.memberships m
    set status = 'ended',
        ends_at = coalesce(m.ends_at, now()),
        updated_at = now()
    where m.church_id = v_group.church_id
      and m.department_id = v_group.department_id
      and m.person_id = v_person_id
      and m.group_id = new.group_id
      and m.status = 'active'
      and m.legacy_group_member_id is distinct from new.id;
  end if;

  insert into public.memberships (
    person_id,
    church_id,
    department_id,
    group_id,
    role,
    status,
    starts_at,
    ends_at,
    legacy_group_member_id,
    legacy_member_directory_id
  )
  values (
    v_person_id,
    v_group.church_id,
    v_group.department_id,
    new.group_id,
    case when new.role_in_group = 'leader' then 'leader' else 'member' end,
    v_status,
    coalesce(new.joined_at, now()),
    v_ends_at,
    new.id,
    v_legacy_member_directory_id
  )
  on conflict (legacy_group_member_id) do update set
    person_id = excluded.person_id,
    church_id = excluded.church_id,
    department_id = excluded.department_id,
    group_id = excluded.group_id,
    role = excluded.role,
    status = excluded.status,
    ends_at = case when excluded.status = 'active' then null
      else coalesce(memberships.ends_at, excluded.ends_at) end,
    legacy_member_directory_id = excluded.legacy_member_directory_id,
    updated_at = now();

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_directory_to_group_members()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_group_id uuid;
  v_group_member_id uuid;
begin
  select id
  into v_group_id
  from public.groups
  where church_id = NEW.church_id
    and department_id = NEW.department_id
    and name = NEW.group_name
    and is_active = true
  limit 1;

  if not coalesce(NEW.is_active, true) or v_group_id is null then
    update public.group_members
    set is_active = false
    where member_directory_id = NEW.id
      and is_active = true;

    return NEW;
  end if;

  insert into public.group_members (
    group_id,
    profile_id,
    member_directory_id,
    role_in_group,
    is_active,
    joined_at
  )
  values (
    v_group_id,
    NEW.profile_id,
    NEW.id,
    case when NEW.role_in_group = 'leader' then 'leader' else 'member' end,
    true,
    coalesce(NEW.joined_at, now())
  )
  on conflict (group_id, member_directory_id) do update
  set profile_id = excluded.profile_id,
      role_in_group = excluded.role_in_group,
      is_active = true
  returning id into v_group_member_id;

  update public.group_members
  set is_active = false
  where member_directory_id = NEW.id
    and id <> v_group_member_id
    and is_active = true;

  return NEW;
end;
$function$;

--
-- PostgreSQL database dump
--


-- Dumped from database version 17.6
-- Dumped by pg_dump version 17.6

SET LOCAL statement_timeout = 0;
SET LOCAL lock_timeout = 0;
SET LOCAL idle_in_transaction_session_timeout = 0;
SET LOCAL transaction_timeout = 0;
SET LOCAL client_encoding = 'UTF8';
SET LOCAL standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', true);
SET LOCAL check_function_bodies = false;
SET LOCAL xmloption = content;
SET LOCAL client_min_messages = warning;
SET LOCAL row_security = off;

SET LOCAL default_tablespace = '';

SET LOCAL default_table_access_method = heap;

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



ALTER TABLE public.group_members DISABLE TRIGGER USER;
INSERT INTO public.group_members SELECT * FROM private.retired_group_members_backup;
ALTER TABLE public.group_members ENABLE TRIGGER USER;
ALTER TABLE public.attendance ADD CONSTRAINT attendance_group_member_id_fkey FOREIGN KEY(group_member_id) REFERENCES public.group_members(id) ON DELETE SET NULL;
ALTER TABLE public.memberships ADD CONSTRAINT memberships_legacy_group_member_id_fkey FOREIGN KEY(legacy_group_member_id) REFERENCES public.group_members(id) ON DELETE SET NULL;
ALTER FUNCTION public.guard_group_member_authority() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.guard_group_member_authority() FROM PUBLIC,anon,authenticated,service_role;
ALTER FUNCTION public.guard_group_member_directory_reference() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.guard_group_member_directory_reference() FROM PUBLIC,anon,authenticated,service_role;
ALTER FUNCTION public.phase2_end_membership_on_group_member_delete() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.phase2_end_membership_on_group_member_delete() FROM PUBLIC,anon,authenticated,service_role;
ALTER FUNCTION public.phase2_sync_group_member() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.phase2_sync_group_member() FROM PUBLIC,anon,authenticated,service_role;
ALTER FUNCTION public.sync_directory_to_group_members() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sync_directory_to_group_members() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.guard_group_member_authority() TO postgres;
GRANT EXECUTE ON FUNCTION public.guard_group_member_authority() TO service_role;
GRANT EXECUTE ON FUNCTION public.guard_group_member_directory_reference() TO postgres;
GRANT EXECUTE ON FUNCTION public.guard_group_member_directory_reference() TO service_role;
GRANT EXECUTE ON FUNCTION public.phase2_end_membership_on_group_member_delete() TO postgres;
GRANT EXECUTE ON FUNCTION public.phase2_end_membership_on_group_member_delete() TO service_role;
GRANT EXECUTE ON FUNCTION public.phase2_sync_group_member() TO postgres;
GRANT EXECUTE ON FUNCTION public.phase2_sync_group_member() TO service_role;
GRANT EXECUTE ON FUNCTION public.sync_directory_to_group_members() TO postgres;
GRANT EXECUTE ON FUNCTION public.sync_directory_to_group_members() TO service_role;
ALTER TABLE public.group_members OWNER TO postgres;

DO $$ BEGIN
 IF EXISTS ((SELECT * FROM public.group_members EXCEPT SELECT * FROM private.retired_group_members_backup)
 UNION ALL (SELECT * FROM private.retired_group_members_backup EXCEPT SELECT * FROM public.group_members)) THEN RAISE EXCEPTION 'Restored legacy rows differ'; END IF;
END $$;
COMMIT;
