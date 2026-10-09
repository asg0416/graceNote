-- Metadata only: no application row values are selected.
SELECT jsonb_build_object(
 'date', current_date::text,
 'project', 'GraceNote-dev',
 'scope', 'public base tables; no application row data',
 'tables', (
  SELECT jsonb_agg(jsonb_build_object(
   'name', c.relname,
   'description', obj_description(c.oid, 'pg_class'),
   'rls', c.relrowsecurity,
   'columns', (SELECT jsonb_agg(jsonb_build_object(
      'column', a.attname, 'type', format_type(a.atttypid,a.atttypmod),
      'nullable', CASE WHEN a.attnotnull THEN 'NO' ELSE 'YES' END,
      'description', col_description(c.oid,a.attnum)) ORDER BY a.attnum)
     FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped),
   'foreign_keys', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', k.conname, 'definition',pg_get_constraintdef(k.oid)) ORDER BY k.conname),'[]'::jsonb)
     FROM pg_constraint k WHERE k.conrelid=c.oid AND k.contype='f')
  ) ORDER BY c.relname)
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='r'
 )) AS schema_metadata;
