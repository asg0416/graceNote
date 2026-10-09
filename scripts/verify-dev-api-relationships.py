#!/usr/bin/env python3
"""개인정보를 요청하지 않는 0행 조회로 개발 REST 관계 모호성을 검증한다."""
import argparse
import base64
import json
from pathlib import Path
import urllib.error
import urllib.parse
import urllib.request

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--config', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--relationship-service-keys', type=Path, required=True,
                    help='로그인 필수 표의 0행 관계 검사에만 사용할 비공개 개발 키 파일')
args = parser.parse_args()
config = json.loads(args.config.read_text())
url = config['SUPABASE_URL'].rstrip('/')
if url != 'https://eftdfxmdiefdduksdpwg.supabase.co':
    raise SystemExit('개발 프로젝트만 검사할 수 있습니다.')
service_key = None
if args.relationship_service_keys:
    keys = json.loads(args.relationship_service_keys.read_text())
    service_key = next(k['api_key'] for k in keys if k.get('name') == 'service_role')
    payload = service_key.split('.')[1]
    claims = json.loads(base64.urlsafe_b64decode(payload + '=' * (-len(payload) % 4)))
    if claims.get('ref') != 'eftdfxmdiefdduksdpwg' or claims.get('role') != 'service_role':
        raise SystemExit('개발 관계 검사 키가 아닙니다.')


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


opener = urllib.request.build_opener(NoRedirect)
queries = [
    ('memberships', 'id,groups!memberships_group_id_fkey(name,departments(name,profile_mode))'),
    ('memberships', 'id,departments!memberships_department_id_fkey(name)'),
    ('attendance', 'id,memberships!attendance_membership_id_fkey(id)'),
    ('prayer_entries', 'id,memberships!prayer_entries_membership_id_fkey(id)'),
    ('memberships', 'id,groups(name,departments(name,profile_mode))'),
    ('memberships', 'id,departments(name)'),
    ('attendance', 'id,memberships(id)'),
    ('prayer_entries', 'id,memberships(id)'),
    ('weekly_joint_groups', 'id,acting:groups!weekly_joint_groups_acting_group_id_fkey(id),source:groups!weekly_joint_groups_source_group_id_fkey(id),departments(id)'),
    ('department_transfers', 'id,departments(id)'),
    ('account_admin_scopes', 'id,scope_role,department_id,status,starts_at,ends_at'),
    ('person_department_directory_read', 'membership_id,person_id,department_id,membership_state'),
    ('memberships', 'id,people!memberships_person_id_fkey(id,display_name),churches!memberships_church_id_fkey(id),departments!memberships_department_id_fkey(id,church_id),groups!memberships_group_id_fkey(id,name,church_id,department_id)'),
]
results = []
for table, selection in queries:
    query = urllib.parse.urlencode({'select': selection, 'limit': 0})
    # Metadata checks use a server key because canonical tables deny anonymous reads.
    key = service_key
    headers = {'apikey': key}
    if key == service_key:
        headers['Authorization'] = 'Bearer ' + key
    request = urllib.request.Request(
        f'{url}/rest/v1/{table}?{query}',
        headers=headers)
    try:
        with opener.open(request, timeout=15) as response:
            passed = response.status == 200 and json.loads(response.read()) == []
            results.append({'table': table, 'select': selection, 'passed': passed,
                            'scope': 'relationship metadata only; not an RLS authorization test'})
    except urllib.error.HTTPError as error:
        body = json.loads(error.read())
        results.append({'table': table, 'select': selection, 'passed': False,
                        'status': error.code, 'error_code': body.get('code')})
args.output.write_text(json.dumps(results, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'passed': all(r['passed'] for r in results), 'checks': len(results)}))
raise SystemExit(0 if all(r['passed'] for r in results) else 1)
