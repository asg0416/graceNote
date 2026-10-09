#!/usr/bin/env python3
"""제거 후보 무결성 검사 및 이미 제거된 격리 DB의 롤백 시험만 실행한다."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--test-local', action='store_true')
args = parser.parse_args()
manifest_path = root / 'supabase/candidates/identity-retirement-manifest.json'
manifest = json.loads(manifest_path.read_text())
for entry in manifest['ordered_candidates'] + manifest['post_removal_tests']:
    path = (root / entry['path']).resolve()
    if root / 'supabase' not in path.parents:
        raise SystemExit('허용하지 않은 경로')
    if hashlib.sha256(path.read_bytes()).hexdigest() != entry['sha256']:
        raise SystemExit('검토 후 변경된 파일: ' + entry['path'])
print('후보 5개와 시험 31개 파일 무결성 확인')
if not args.test_local:
    raise SystemExit(0)

container = manifest['allowed_container']
if container != 'groo-person-replay-20260908-v5':
    raise SystemExit('격리 검증 컨테이너만 허용')
state = json.loads(subprocess.check_output(['docker', 'inspect', container]))[0]
if (not state['State']['Running'] or state['HostConfig']['NetworkMode'] != 'none'
        or state['HostConfig'].get('PortBindings')):
    raise SystemExit('네트워크·포트가 차단된 실행 중 로컬 DB가 필요합니다.')
command = ['docker', 'exec', '-i', container, 'sh', '-c',
           'PGPASSWORD="$POSTGRES_PASSWORD" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1']
guard = b"DO $$ BEGIN IF to_regclass('public.member_profiles') IS NOT NULL OR to_regclass('public.person_identifiers') IS NOT NULL THEN RAISE EXCEPTION 'Apply reviewed local retirement first'; END IF; END $$;"
subprocess.run(command, input=guard, check=True, stdout=subprocess.DEVNULL)
logs = root / '.local-backups/2026-09-07/identity-retirement-final-tests'
logs.mkdir(parents=True, exist_ok=True, mode=0o700)
result = {'container': container, 'network': 'none', 'complete': False,
          'manifest_sha256': hashlib.sha256(manifest_path.read_bytes()).hexdigest(), 'tests': []}
evidence = root / 'docs/release/evidence/identity-retirement-final-tests-20260908.json'
for entry in manifest['post_removal_tests']:
    path = root / entry['path']
    process = subprocess.run(command, input=path.read_bytes(), stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
    log = logs / (path.stem + '.log')
    log.touch(mode=0o600, exist_ok=True)
    log.write_bytes(process.stdout)
    result['tests'].append({'test': path.stem, 'exit_code': process.returncode})
    evidence.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    print(path.stem, process.returncode, flush=True)
    if process.returncode:
        raise SystemExit('실패. 비공개 로그 확인 필요; 이후 시험은 실행하지 않았습니다.')
result['complete'] = True
evidence.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
