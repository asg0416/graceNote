BEGIN;
SET LOCAL search_path = '';
WITH objects AS (
SELECT 'relation' kind,n.nspname||'.'||c.relname name,
 jsonb_build_object('kind',c.relkind,'owner',pg_get_userbyid(c.relowner),'rls',c.relrowsecurity,'force_rls',c.relforcerowsecurity,'options',c.reloptions,'replica_identity',c.relreplident,
 'view_hash',CASE WHEN c.relkind IN ('v','m') THEN md5(pg_get_viewdef(c.oid,false)) END,
 'anon_select',has_table_privilege('anon',c.oid,'SELECT'),'anon_insert',has_table_privilege('anon',c.oid,'INSERT'),'anon_update',has_table_privilege('anon',c.oid,'UPDATE'),'anon_delete',has_table_privilege('anon',c.oid,'DELETE'),
 'auth_select',has_table_privilege('authenticated',c.oid,'SELECT'),'auth_insert',has_table_privilege('authenticated',c.oid,'INSERT'),'auth_update',has_table_privilege('authenticated',c.oid,'UPDATE'),'auth_delete',has_table_privilege('authenticated',c.oid,'DELETE')) details
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('public','private') AND c.relkind IN ('r','p','v','m')
UNION ALL
SELECT 'column',n.nspname||'.'||c.relname||'.'||a.attname,
 jsonb_build_object('type',format_type(a.atttypid,a.atttypmod),'not_null',a.attnotnull,'identity',a.attidentity,'generated',a.attgenerated,'default_hash',md5(pg_get_expr(d.adbin,d.adrelid)))
FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid JOIN pg_namespace n ON n.oid=c.relnamespace LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
WHERE n.nspname IN ('public','private') AND c.relkind IN ('r','p','v','m') AND a.attnum>0 AND NOT a.attisdropped
UNION ALL
SELECT 'constraint',n.nspname||'.'||c.relname||'.'||p.conname,
 jsonb_build_object('definition_hash',md5(pg_get_constraintdef(p.oid,false)),'validated',p.convalidated,'deferrable',p.condeferrable,'deferred',p.condeferred)
FROM pg_constraint p JOIN pg_class c ON c.oid=p.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('public','private')
UNION ALL
SELECT 'index',n.nspname||'.'||c.relname||'.'||i.relname,
 jsonb_build_object('definition_hash',md5(pg_get_indexdef(x.indexrelid)),'valid',x.indisvalid,'ready',x.indisready)
FROM pg_index x JOIN pg_class c ON c.oid=x.indrelid JOIN pg_class i ON i.oid=x.indexrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('public','private')
UNION ALL
SELECT 'trigger',n.nspname||'.'||c.relname||'.'||t.tgname,
 jsonb_build_object('definition_hash',md5(pg_get_triggerdef(t.oid,false)),'enabled',t.tgenabled)
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('public','private','auth','storage') AND NOT t.tgisinternal
UNION ALL
SELECT 'policy',n.nspname||'.'||c.relname||'.'||p.polname,
 jsonb_build_object('command',p.polcmd,'permissive',p.polpermissive,'roles',(SELECT jsonb_agg(CASE WHEN r=0 THEN 'public' ELSE pg_get_userbyid(r) END ORDER BY CASE WHEN r=0 THEN 'public' ELSE pg_get_userbyid(r) END) FROM unnest(p.polroles) r),'using_hash',md5(pg_get_expr(p.polqual,p.polrelid)),'check_hash',md5(pg_get_expr(p.polwithcheck,p.polrelid)))
FROM pg_policy p JOIN pg_class c ON c.oid=p.polrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('public','private','auth','storage')
UNION ALL
SELECT 'enum',n.nspname||'.'||t.typname,jsonb_build_object('labels',jsonb_agg(e.enumlabel ORDER BY e.enumsortorder))
FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace JOIN pg_enum e ON e.enumtypid=t.oid WHERE n.nspname IN ('public','private') GROUP BY n.nspname,t.typname
) SELECT kind,name,details FROM objects ORDER BY kind,name;
COMMIT;
