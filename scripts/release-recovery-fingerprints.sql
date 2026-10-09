
CREATE TEMP TABLE release_fingerprints(schema_name text,table_name text,row_count bigint,fingerprint text);
DO $$ DECLARE r record; n bigint; h text; BEGIN
 FOR r IN SELECT schemaname,tablename FROM pg_tables WHERE schemaname IN ('public','auth','storage','private') ORDER BY 1,2 LOOP
 EXECUTE format('SELECT count(*),md5(string_agg(j, chr(10) ORDER BY j)) FROM (SELECT to_jsonb(t)::text j FROM %I.%I t) s',r.schemaname,r.tablename) INTO n,h;
 INSERT INTO release_fingerprints VALUES(r.schemaname,r.tablename,n,h);
 END LOOP;
END $$;
SELECT jsonb_build_object('tables',(SELECT jsonb_agg(to_jsonb(t) ORDER BY schema_name,table_name) FROM release_fingerprints t),'relation_security',(SELECT md5(string_agg(concat_ws(':',n.nspname,c.relname,c.relkind,c.relrowsecurity,c.relforcerowsecurity,c.relowner,coalesce(c.relacl,acldefault('r',c.relowner))),chr(10) ORDER BY n.nspname,c.relname)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('public','auth','storage','private') AND c.relkind IN ('r','v','m','p')),'policies',(SELECT md5(string_agg(row_to_json(p)::text,chr(10) ORDER BY schemaname,tablename,policyname)) FROM pg_policies p WHERE schemaname IN ('public','auth','storage','private')));
