#!/usr/bin/env python3
"""보관 백업과 격리 복원본의 Auth/Storage COPY 값을 비교한다. 행 값은 출력하지 않는다."""
from collections import Counter
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--replay-version', choices=['v2', 'v3', 'v4', 'v5'], default='v2')
version = parser.parse_args().replay_version
CONTAINER = 'groo-person-replay-20260908-' + version
state = json.loads(subprocess.check_output(['docker', 'inspect', CONTAINER]))[0]
if not state['State']['Running'] or state['HostConfig']['NetworkMode'] != 'none' or state['HostConfig'].get('PortBindings'):
    raise SystemExit('지정된 격리 로컬 복원본만 허용합니다.')
source = ROOT / '.local-backups/2026-09-07/person-replay-original-auth-storage-data.sql'
lines = iter(source.read_text().splitlines())
results = []
for line in lines:
    match = re.fullmatch(r'COPY (auth|storage)\.([a-z_][a-z_0-9]*) \(([^\n]+)\) FROM stdin;', line)
    if not match:
        continue
    schema, table, raw_columns = match.groups()
    columns = [column.strip().strip('"') for column in raw_columns.split(',')]
    if any(not re.fullmatch(r'[a-z_][a-z_0-9]*', column) for column in columns):
        raise SystemExit('검토되지 않은 컬럼 이름')
    original = []
    for row in lines:
        if row == r'\.': break
        original.append(row)
    sql = 'COPY "' + schema + '"."' + table + '" (' + ','.join('"'+c+'"' for c in columns) + ') TO STDOUT;'
    process = subprocess.run(['docker', 'exec', '-i', CONTAINER, 'sh', '-c',
        'PGPASSWORD="$POSTGRES_PASSWORD" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -qAt'],
        input=sql.encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if process.returncode:
        raise SystemExit('읽기 실패: ' + schema + '.' + table)
    actual = process.stdout.decode().splitlines()
    before, after = Counter(original), Counter(actual)
    results.append({'table': schema+'.'+table, 'columns': len(columns),
                    'source_rows': len(original), 'replayed_rows': len(actual),
                    'removed_or_changed': sum((before-after).values()),
                    'added_or_changed': sum((after-before).values()), 'equal': before == after})
if not results:
    raise SystemExit('원본 COPY 테이블을 찾지 못했습니다.')
result = {'container': CONTAINER, 'source_sha256': hashlib.sha256(source.read_bytes()).hexdigest(),
          'tables': results, 'all_equal': all(row['equal'] for row in results),
          'scope': '백업에 포함된 Auth/Storage 테이블 COPY 행 값 비교. 인증 API·토큰 유효성·실제 Storage 파일·시퀀스/서비스 설정은 제외.'}
(ROOT / ('docs/release/evidence/person-replay-auth-storage-data-20260908' + ('-' + version if version in {'v3', 'v4', 'v5'} else '') + '.json')).write_text(
    json.dumps(result, ensure_ascii=False, indent=2)+'\n')
print(json.dumps({'compared_tables': len(results), 'all_equal': result['all_equal'],
                  'different_tables': [row['table'] for row in results if not row['equal']]}, ensure_ascii=False))
raise SystemExit(0 if result['all_equal'] else 1)
