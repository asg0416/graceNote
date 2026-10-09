-- DEV and isolated-local verified: group identity stays stable; update its active directory projection atomically.
BEGIN;
CREATE OR REPLACE FUNCTION public.rename_member_directory_group_assignments(p_church_id uuid,p_department_id uuid,p_old_group_name text,p_new_group_name text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE changed integer; actual_name text;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND (
  auth.uid() IS NULL OR NOT (coalesce(public.check_is_master(),false) OR coalesce(public.is_admin_approved(p_church_id),false))
 ) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.'; END IF;
 IF p_church_id IS NULL OR p_department_id IS NULL OR NOT EXISTS(
  SELECT 1 FROM public.departments WHERE id=p_department_id AND church_id=p_church_id
 ) OR nullif(btrim(p_old_group_name),'') IS NULL OR nullif(btrim(p_new_group_name),'') IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Valid church, department and group names required.';
 END IF;
 SELECT name INTO actual_name FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_new_group_name);
 IF actual_name IS NULL OR EXISTS(SELECT 1 FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_old_group_name) AND btrim(name)<>btrim(p_new_group_name)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Rename the group record before synchronizing its projection.';
 END IF;
 UPDATE public.member_directory SET group_name=actual_name
 WHERE church_id=p_church_id AND department_id=p_department_id
  AND btrim(group_name)=btrim(p_old_group_name) AND is_active IS NOT FALSE;
 GET DIAGNOSTICS changed=ROW_COUNT;
 RETURN changed;
END $$;
REVOKE ALL ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) TO authenticated,service_role;
COMMENT ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) IS '구형 클라이언트 호환 전용. 승인된 교회 관리자만 호출. 새 클라이언트는 groups 갱신의 원자적 트리거를 사용한다.';

CREATE OR REPLACE FUNCTION private.sync_group_name_projection()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.church_id IS DISTINCT FROM OLD.church_id OR NEW.department_id IS DISTINCT FROM OLD.department_id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Rename and group relocation require separate workflows.';
 END IF;
 IF nullif(btrim(NEW.name),'') IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Group name cannot be blank.';
 END IF;
 IF EXISTS(SELECT 1 FROM public.groups g WHERE g.id<>NEW.id AND g.church_id=OLD.church_id
  AND g.department_id=OLD.department_id AND btrim(g.name) IN (btrim(OLD.name),btrim(NEW.name))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve ambiguous group names before renaming.';
 END IF;
 -- RLS on the triggering groups write authorizes the actor. This trigger is not callable as an RPC.
 UPDATE public.member_directory SET group_name=NEW.name
 WHERE church_id=OLD.church_id AND department_id=OLD.department_id
  AND btrim(group_name)=btrim(OLD.name) AND is_active IS NOT FALSE;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.sync_group_name_projection() FROM PUBLIC,anon,authenticated,service_role;
DROP TRIGGER IF EXISTS sync_group_name_projection ON public.groups;
CREATE TRIGGER sync_group_name_projection AFTER UPDATE OF name ON public.groups
FOR EACH ROW WHEN (OLD.name IS DISTINCT FROM NEW.name)
EXECUTE FUNCTION private.sync_group_name_projection();
COMMIT;
