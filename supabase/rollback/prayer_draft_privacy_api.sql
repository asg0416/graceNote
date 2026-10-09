BEGIN;
DROP TRIGGER clear_pending_draft_on_publication ON public.prayer_entries;
DROP FUNCTION private.clear_pending_draft_on_publication();
DROP FUNCTION public.get_prayer_pending_drafts(uuid[]);
COMMIT;
