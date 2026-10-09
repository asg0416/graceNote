#!/usr/bin/env python3
"""원본 COPY 데이터와 격리 복원본을 비교한다. 결과에는 실제 행 값을 쓰지 않는다."""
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
parser.add_argument('--retired-identity-mirrors', action='store_true')
arguments = parser.parse_args()
version = arguments.replay_version
retired = {'member_profiles', 'person_identifiers'} if arguments.retired_identity_mirrors else set()
CONTAINER = 'groo-person-replay-20260908-' + version
state = json.loads(subprocess.check_output(['docker', 'inspect', CONTAINER]))[0]
if not state['State']['Running'] or state['HostConfig']['NetworkMode'] != 'none' or state['HostConfig'].get('PortBindings'):
    raise SystemExit('실행 중인 격리 로컬 재현 DB만 허용합니다.')
source = ROOT / '.local-backups/2026-09-07/prod-app-data.sql'
lines = iter(source.read_text().splitlines())
report = []
source_tables, replayed_tables = {}, {}
for line in lines:
    match = re.fullmatch(r'COPY public\.([a-z_][a-z_0-9]*) \(([^\n]+)\) FROM stdin;', line)
    if not match:
        continue
    table, raw_columns = match.groups()
    columns = [column.strip().strip('"') for column in raw_columns.split(',')]
    if any(not re.fullmatch(r'[a-z_][a-z_0-9]*', column) for column in columns):
        raise SystemExit('검토되지 않은 컬럼 이름입니다.')
    original = []
    for row in lines:
        if row == r'\.':
            break
        original.append(row)
    if table in retired:
        source_tables[table] = [dict(zip(columns, row.split('\t'))) for row in original]
        check = subprocess.run(['docker', 'exec', '-i', CONTAINER, 'sh', '-c',
            'PGPASSWORD="$POSTGRES_PASSWORD" psql -U supabase_admin -d postgres -qAt -v ON_ERROR_STOP=1'],
            input=("SELECT to_regclass('public." + table + "') IS NULL;").encode(),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if check.returncode or check.stdout.decode().strip() != 't':
            raise SystemExit('제거 대상으로 지정한 중복 표가 여전히 존재합니다: ' + table)
        report.append({'table': table, 'source_rows': len(original), 'explicitly_retired': True,
                       'removed_or_changed_rows': len(original), 'added_or_changed_rows': 0})
        continue
    select_columns = ','.join('"' + column + '"' for column in columns)
    sql = 'COPY public."' + table + '" (' + select_columns + ') TO STDOUT;'
    run = subprocess.run(['docker', 'exec', '-i', CONTAINER, 'sh', '-c',
        'PGPASSWORD="$POSTGRES_PASSWORD" psql -U supabase_admin -d postgres -qAt -v ON_ERROR_STOP=1'],
        input=sql.encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if run.returncode:
        raise SystemExit('로컬 테이블 비교 실패: ' + table)
    actual = run.stdout.decode().splitlines()
    source_tables[table] = [dict(zip(columns, row.split('\t'))) for row in original]
    replayed_tables[table] = [dict(zip(columns, row.split('\t'))) for row in actual]
    old_counts, new_counts = Counter(original), Counter(actual)
    entry = {'table': table, 'source_rows': len(original), 'replayed_rows': len(actual),
             'removed_or_changed_rows': sum((old_counts-new_counts).values()),
             'added_or_changed_rows': sum((new_counts-old_counts).values())}
    if 'id' in columns:
        index = columns.index('id')
        old = {row.split('\t')[index]: row.split('\t') for row in original}
        new = {row.split('\t')[index]: row.split('\t') for row in actual}
        changes = Counter()
        for key in old.keys() & new.keys():
            for i, name in enumerate(columns):
                if old[key][i] != new[key][i]:
                    changes[name] += 1
        entry.update({'removed_ids': len(old.keys()-new.keys()), 'added_ids': len(new.keys()-old.keys()),
                      'changed_columns': dict(changes)})
    report.append(entry)
null = r'\N'
by_id = lambda rows: {row['id']: row for row in rows}
original_people = by_id(source_tables['people'])
original_directories = by_id(source_tables['member_directory'])
profile_mapping = {}
for profile in source_tables['profiles']:
    directories = [d for d in original_directories.values() if d['profile_id'] == profile['id']]
    person_ids = {d['person_id'] for d in directories}
    if profile['person_id'] == null and len(person_ids) == 1 and null not in person_ids:
        person_id = next(iter(person_ids))
        person = original_people.get(person_id)
        if person and person['primary_profile_id'] == profile['id'] and all(
                d['church_id'] == profile['church_id'] == person['church_id'] for d in directories):
            profile_mapping[profile['id']] = person_id
    elif profile['is_master'] == 't' and profile['church_id'] == null and profile['department_id'] == null and profile['person_id'] != null and profile['person_id'] not in original_people:
        references = directories + [row for table in ['member_profiles', 'group_members']
                                    for row in source_tables[table] if row['profile_id'] == profile['id']]
        references += [row for row in source_tables['person_identifiers'] if row['source_id'] == profile['id']]
        if not references:
            profile_mapping[profile['id']] = null

failures = []
changed_people = set(profile_mapping.values()) - {null}
for table, old_rows in source_tables.items():
    if table in retired:
        continue
    if not old_rows:
        if replayed_tables[table]: failures.append(table + ': 원본 빈 테이블에 행 추가')
        continue
    if 'id' not in old_rows[0]:
        if Counter(json.dumps(row, sort_keys=True) for row in old_rows) != Counter(json.dumps(row, sort_keys=True) for row in replayed_tables[table]):
            failures.append(table + ': ID 없는 원본 행 변경')
        continue
    old, new = by_id(old_rows), by_id(replayed_tables[table])
    if old.keys() != new.keys():
        failures.append(table + ': 행 ID 추가 또는 삭제')
    for key in old.keys() & new.keys():
        before, after = old[key], new[key]
        for column in before:
            if before[column] == after[column]: continue
            allowed = False
            if table == 'group_members' and before['member_directory_id'] != null and before['member_directory_id'] not in original_directories:
                allowed = (column == 'member_directory_id' and after[column] == null) or (column == 'is_active' and after[column] == 'f')
            elif table == 'profiles':
                allowed = column == 'person_id' and profile_mapping.get(key) == after[column]
            elif table == 'member_profiles':
                mapped = profile_mapping.get(before['profile_id'])
                allowed = mapped not in (None, null) and after['person_id'] == mapped and column in ('person_id', 'updated_at')
            elif table == 'person_identifiers':
                allowed = before['source_table'] == 'profiles' and column == 'person_id' and profile_mapping.get(before['source_id']) == after[column]
            elif table == 'people':
                allowed = key in changed_people and column == 'updated_at'
            if not allowed:
                failures.append(table + '.' + column + ': 검증한 원본 연결 규칙 밖의 변경')
original_profiles = by_id(source_tables['profiles'])
context_results = []
for table in ['member_profiles', 'person_identifiers']:
    if table in retired:
        continue
    query = 'COPY public.' + table + ' (id,church_id) TO STDOUT;'
    process = subprocess.run(['docker', 'exec', '-i', CONTAINER, 'sh', '-c',
        'PGPASSWORD="$POSTGRES_PASSWORD" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -qAt'],
        input=query.encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if process.returncode: raise SystemExit('교회 구분 값 읽기 실패: ' + table)
    actual_contexts = dict(row.split('\t') for row in process.stdout.decode().splitlines())
    mismatches = 0
    for row in source_tables[table]:
        if table == 'member_profiles':
            directory_id, profile_id = row['member_directory_id'], row['profile_id']
        else:
            directory_id = row['source_id'] if row['source_table'] == 'member_directory' else null
            profile_id = row['source_id'] if row['source_table'] == 'profiles' else null
        expected = next((value for value in [
            original_directories.get(directory_id, {}).get('church_id'),
            original_profiles.get(profile_id, {}).get('church_id'),
            original_people.get(row['person_id'], {}).get('church_id')
        ] if value not in (None, null)), None)
        if expected is None or actual_contexts.get(row['id']) != expected:
            mismatches += 1
    context_results.append({'table': table, 'rows': len(source_tables[table]), 'mismatches': mismatches})
    if mismatches: failures.append(table + ': 원본 교회 문맥과 새 church_id 불일치')

result = {'container': CONTAINER, 'source_sha256': hashlib.sha256(source.read_bytes()).hexdigest(),
          'explicitly_retired_tables': sorted(retired),
          'scope': ('원본 public 컬럼 값·행 수 비교. 두 중복 표는 명시적 제거로 별도 표시하며 중복성 증명은 별도 보고서 참조. Auth/Storage는 별도 검증.' if retired else '원본 public 기존 COPY 컬럼 전체 값·행 수와 신규 member_profiles/person_identifiers church_id 검증. 나머지 신규 데이터·Auth/Storage는 별도 검증.'),
          'explicit_profile_links_proven_from_original': len(changed_people),
          'new_church_context_columns': context_results,
          'unexpected_changes': sorted(set(failures)),
          'original_column_changes_verified': not failures,
          'tables': report}
(ROOT / ('docs/release/evidence/person-replay-source-data-comparison-20260908' + ('-' + version if version in {'v3', 'v4', 'v5'} else '') + ('-retired-mirrors' if retired else '') + '.json')).write_text(
    json.dumps(result, ensure_ascii=False, indent=2) + '\n')
for entry in report:
    if entry['removed_or_changed_rows'] or entry['added_or_changed_rows']:
        print(json.dumps(entry, ensure_ascii=False))
print('비교한 public 테이블:', len(report))
print('원본의 명시적 연결로 설명되지 않는 변경:', len(failures))
if failures:
    raise SystemExit(1)
