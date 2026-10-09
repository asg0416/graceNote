#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""단일 후보에서 검토 가능한 설치 단계와 해시 목록을 만든다. DB 실행 없음."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / 'supabase/candidates/account_erasure_pipeline.sql').read_text()
access_start = source.index('DO $function$ DECLARE tab record;')
access_end = source.index('CREATE OR REPLACE FUNCTION public.prepare_account_erasure', access_start)
access = source[access_start:access_end]
finish_start = source.index('DROP TRIGGER IF EXISTS finish_account_erasure ON auth.users;')
finish_end = source.index('CREATE OR REPLACE FUNCTION public.get_account_erasure_receipt', finish_start)
finish = source[finish_start:finish_end]
enable_start = source.index('-- Enable only after every installed table')
enable = source[enable_start:source.rindex('COMMIT;')]
internal = source.replace(access, '').replace(finish, '').replace(enable, '')
stages = {
    '01_internal_disabled.sql': internal,
    '02_access_guards.sql': '-- 삭제 작업표가 비어 있는 상태에서만 적용한다. 작업 시작은 아직 불가.\nBEGIN;\nDO $$ BEGIN IF EXISTS(SELECT 1 FROM private.account_erasure_jobs) THEN RAISE EXCEPTION \'Existing erasure job requires manual deployment review\'; END IF; END $$;\n' + access + '\nCOMMIT;\n',
    '03_completion_enable.sql': 'BEGIN;\n' + finish + enable + '\nCOMMIT;\n',
}
out = root / 'supabase/candidates/account-erasure-stages'
out.mkdir(exist_ok=True)
manifest = {}
for name, content in stages.items():
    (out / name).write_text(content)
    manifest[name] = hashlib.sha256(content.encode()).hexdigest()
(out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print('설치 단계 3개 생성. 원본 후보에서 재현 가능; DB 실행 없음.')
