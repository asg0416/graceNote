-- Independent Storage candidate; apply as the storage.objects owner.
BEGIN;
CREATE TABLE IF NOT EXISTS private.iam_media_ownership (
  object_id uuid PRIMARY KEY REFERENCES storage.objects(id) ON DELETE CASCADE,
  object_name text UNIQUE NOT NULL,
  church_id uuid REFERENCES public.churches(id) ON DELETE SET NULL,
  uploader_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  scope_kind text NOT NULL CHECK(scope_kind IN ('church','global','unresolved')),
  recorded_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.iam_media_ownership ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.iam_media_ownership FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION private.iam_media_object_path(p_url text)
RETURNS text LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $$
DECLARE raw text := split_part(split_part(p_url,'?',1),'#',1); decoded bytea := ''::bytea;
  cursor_pos integer := 1; piece text; url text;
BEGIN
  WHILE cursor_pos <= length(raw) LOOP
    piece := substr(raw,cursor_pos,1);
    IF piece='%' THEN
      IF substr(raw,cursor_pos+1,2) !~ '^[0-9a-fA-F]{2}$' THEN RETURN NULL; END IF;
      decoded := decoded || decode(substr(raw,cursor_pos+1,2),'hex');
      cursor_pos := cursor_pos+3;
    ELSE
      decoded := decoded || convert_to(piece,'UTF8'); cursor_pos := cursor_pos+1;
    END IF;
  END LOOP;
  url := convert_from(decoded,'UTF8');
  IF url !~* '^https?://[^/]+/storage/v1/(object|render/image)/(public|sign|authenticated)/iam-images/' THEN RETURN NULL; END IF;
  RETURN regexp_replace(url,'^https?://[^/]+/storage/v1/(object|render/image)/(public|sign|authenticated)/iam-images/','','i');
EXCEPTION WHEN character_not_in_repertoire OR untranslatable_character THEN RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.iam_media_object_path(text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.record_iam_media_upload()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor public.profiles;
BEGIN
  -- Storage persists metadata after its user-permission transaction; JWT context
  -- can be absent here, while owner_id is assigned by the Storage service.
  SELECT * INTO actor FROM public.profiles WHERE id::text=NEW.owner_id;
  IF auth.uid() IS NOT NULL AND NEW.owner_id IS DISTINCT FROM auth.uid()::text THEN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Media uploader must match authenticated account';
  END IF;
  INSERT INTO private.iam_media_ownership(object_id,object_name,church_id,uploader_id,scope_kind)
  VALUES(NEW.id,NEW.name,CASE WHEN actor.is_master IS NOT TRUE THEN actor.church_id END,actor.id,
    CASE WHEN actor.is_master IS TRUE THEN 'global' WHEN actor.church_id IS NOT NULL THEN 'church' ELSE 'unresolved' END);
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.record_iam_media_upload() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS record_iam_media_upload ON storage.objects;
CREATE TRIGGER record_iam_media_upload AFTER INSERT ON storage.objects
  FOR EACH ROW WHEN(NEW.bucket_id='iam-images') EXECUTE FUNCTION private.record_iam_media_upload();

-- A message URL never grants a church administrator ownership of someone else's upload.
-- A master explicitly publishing to a scope may allocate the asset to that scope.
CREATE OR REPLACE FUNCTION private.assign_master_iam_media_scope()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NOT coalesce(public.check_is_master(),false) THEN RETURN NEW; END IF;
  UPDATE private.iam_media_ownership ownership
  SET church_id=NEW.church_id,scope_kind=CASE WHEN NEW.church_id IS NULL THEN 'global' ELSE 'church' END
  WHERE ownership.object_name=private.iam_media_object_path(NEW.image_url)
    OR EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(NEW.slides)='array' THEN NEW.slides ELSE '[]'::jsonb END) slide
      WHERE ownership.object_name=private.iam_media_object_path(slide->>'image_url'));
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.assign_master_iam_media_scope() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS assign_master_iam_media_scope ON public.in_app_messages;
CREATE TRIGGER assign_master_iam_media_scope AFTER INSERT OR UPDATE OF church_id,image_url,slides
  ON public.in_app_messages FOR EACH ROW EXECUTE FUNCTION private.assign_master_iam_media_scope();

-- Existing ambiguous/global assets stay master-only; do not guess a former uploader's church.
INSERT INTO private.iam_media_ownership(object_id,object_name,church_id,uploader_id,scope_kind)
SELECT object.id,object.name,
  CASE WHEN refs.total>0 AND refs.global_count=0 AND refs.church_count=1
    AND uploader.is_master IS NOT TRUE AND uploader.church_id=refs.church_id THEN refs.church_id END,
  uploader.id,
  CASE WHEN refs.total>0 AND refs.global_count=0 AND refs.church_count=1
    AND uploader.is_master IS NOT TRUE AND uploader.church_id=refs.church_id THEN 'church'
    WHEN refs.total>0 THEN 'global' ELSE 'unresolved' END
FROM storage.objects object
LEFT JOIN public.profiles uploader ON uploader.id::text=object.owner_id
LEFT JOIN LATERAL (
 SELECT count(*) AS total,count(*) FILTER(WHERE msg.church_id IS NULL) AS global_count,
  count(DISTINCT msg.church_id) AS church_count,(array_agg(msg.church_id))[1] AS church_id
 FROM public.in_app_messages msg WHERE private.iam_media_object_path(msg.image_url)=object.name
  OR EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(msg.slides)='array' THEN msg.slides ELSE '[]'::jsonb END) slide
    WHERE private.iam_media_object_path(slide->>'image_url')=object.name)
) refs ON true
WHERE object.bucket_id='iam-images'
ON CONFLICT(object_id) DO NOTHING;

CREATE OR REPLACE FUNCTION private.can_delete_iam_media(p_name text,p_owner_id text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE actor public.profiles; ownership private.iam_media_ownership;
BEGIN
  IF auth.uid() IS NULL THEN RETURN false; END IF;
  SELECT * INTO actor FROM public.profiles WHERE id=auth.uid();
  IF NOT FOUND THEN RETURN false; END IF;
  -- Saving removes obsolete references; soft deletion retains references for authorization.
  -- Never break another non-deleted message which still uses the same object.
  IF EXISTS(SELECT 1 FROM public.in_app_messages msg WHERE msg.is_deleted IS NOT TRUE
    AND (private.iam_media_object_path(msg.image_url)=p_name
      OR EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(msg.slides)='array' THEN msg.slides ELSE '[]'::jsonb END) slide
        WHERE private.iam_media_object_path(slide->>'image_url')=p_name))) THEN RETURN false; END IF;
  IF actor.is_master IS TRUE THEN RETURN true; END IF;
  IF actor.role IS DISTINCT FROM 'admin' OR actor.admin_status IS DISTINCT FROM 'approved'
    OR actor.church_id IS NULL THEN RETURN false; END IF;
  SELECT * INTO ownership FROM private.iam_media_ownership WHERE object_name=p_name;
  IF NOT FOUND THEN RETURN false; END IF;
  RETURN (ownership.scope_kind='church' AND ownership.church_id=actor.church_id)
    OR (ownership.scope_kind='unresolved' AND ownership.uploader_id=actor.id AND p_owner_id=actor.id::text);
END $$;
REVOKE ALL ON FUNCTION private.can_delete_iam_media(text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.can_delete_iam_media(text,text) TO authenticated;
DROP POLICY IF EXISTS iam_images_auth_delete ON storage.objects;
DROP POLICY IF EXISTS iam_images_scoped_delete ON storage.objects;
CREATE POLICY iam_images_scoped_delete ON storage.objects FOR DELETE TO authenticated
  USING(bucket_id='iam-images' AND private.can_delete_iam_media(name,owner_id));
DROP FUNCTION IF EXISTS public.can_delete_iam_media(text,text) RESTRICT;
COMMIT;
