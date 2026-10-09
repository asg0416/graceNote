-- DEV: the authenticated uploader may remove files in their own inquiry folder.
-- A guessed folder alone does not establish ownership (admin replies use that folder too).
BEGIN;
DROP POLICY IF EXISTS inquiry_images_owner_delete ON storage.objects;
CREATE POLICY inquiry_images_owner_delete ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'inquiry_images'
    AND owner_id = (SELECT auth.uid())::text
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
  );
COMMIT;
