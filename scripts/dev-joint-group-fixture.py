#!/usr/bin/env python3
"""DEV-only synthetic groups. Preserve IDs/credentials privately for repeatable QA."""
import base64
import datetime
import json
import os
from pathlib import Path
import secrets
import urllib.request
import urllib.error
import uuid

ROOT = Path(__file__).resolve().parents[1]
URL = 'https://eftdfxmdiefdduksdpwg.supabase.co'
STATE = ROOT / '.local-backups/2026-09-07/joint-group-fixture.json'
keys = json.loads((ROOT / '.local-backups/2026-09-07/dev-api-keys.json').read_text())
admin = next(k['api_key'] for k in keys if k.get('name') == 'service_role')
anon = next(k['api_key'] for k in keys if k.get('name') == 'anon')
for key in [admin, anon]:
    part = key.split('.')[1]
    assert json.loads(base64.urlsafe_b64decode(part + '=' * (-len(part) % 4)))['ref'] == 'eftdfxmdiefdduksdpwg'
acting = json.loads((ROOT / '.local-backups/2026-09-07/dev-person-test-account.json').read_text())
if STATE.exists():
    state = json.loads(STATE.read_text())
else:
    state = {'email': 'groo-joint-source-' + uuid.uuid4().hex[:8] + '@example.invalid',
             'password': secrets.token_urlsafe(18), 'group_ids': [str(uuid.uuid4()) for _ in range(2)],
             'person_ids': [str(uuid.uuid4()) for _ in range(3)],
             'membership_ids': [str(uuid.uuid4()) for _ in range(4)]}
    fd = os.open(STATE, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(fd)
def save(): STATE.write_text(json.dumps(state, ensure_ascii=False, indent=2))
save()
def api(method, path, body=None, token=None, service=False, prefer=None):
    key = admin if service else anon
    headers = {'apikey': key, 'Authorization': 'Bearer ' + (token or key), 'Content-Type': 'application/json'}
    if prefer: headers['Prefer'] = prefer
    req = urllib.request.Request(URL + path, method=method, headers=headers,
        data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.urlopen(req, timeout=45) as r:
            raw = r.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        data = json.loads(e.read())
        raise RuntimeError(path.split('?')[0] + ' HTTP ' + str(e.code) + ' ' + str(data.get('message', data.get('error_code', '')))) from None
def upsert(table, rows):
    return api('POST', '/rest/v1/' + table + '?on_conflict=id', rows, service=True,
        prefer='resolution=merge-duplicates,return=representation')
if 'user_id' not in state:
    user = api('POST', '/auth/v1/admin/users', {'email': state['email'], 'password': state['password'],
        'email_confirm': True, 'app_metadata': {'groo_synthetic_joint_test': True},
        'user_metadata': {'full_name': '가상 소망조장'}}, service=True)
    state['user_id'] = user['id']; save()
church = api('GET', '/rest/v1/profiles?select=church_id&id=eq.' + acting['user_id'], service=True)[0]['church_id']
assert api('GET', '/rest/v1/churches?select=name&id=eq.' + church, service=True)[0]['name'] == 'GROO 개발 검증 전용 교회'
state.update(church_id=church, department_id=acting['department_id'], acting_group_id=acting['group_id'])
save()
groups = [{'id': gid, 'church_id': church, 'department_id': acting['department_id'], 'name': name,
           'is_active': True, 'active_from': '2026-09-07', 'ended_at': None}
          for gid, name in zip(state['group_ids'], ['합조 연습 · 소망조', '합조 연습 · 평안조'])]
upsert('groups', groups)
people = [{'id': pid, 'church_id': church, 'display_name': name}
          for pid, name in zip(state['person_ids'], ['가상 소망조장', '가상하늘', '가상바다'])]
upsert('people', people)
api('PATCH', '/rest/v1/profiles?id=eq.' + state['user_id'], {
    'church_id': church, 'department_id': acting['department_id'], 'person_id': state['person_ids'][0],
    'full_name': '가상 소망조장', 'role': 'leader', 'is_master': False, 'is_onboarding_complete': True}, service=True)
memberships = []
for i, (person_idx, group_idx, role) in enumerate([(0,0,'leader'),(1,0,'member'),(2,0,'member'),(2,1,'member')]):
    memberships.append({'id': state['membership_ids'][i], 'person_id': state['person_ids'][person_idx],
        'church_id': church, 'department_id': acting['department_id'], 'group_id': state['group_ids'][group_idx],
        'role': role, 'status': 'active', 'starts_at': '2026-09-07T00:00:00+09:00', 'ends_at': None})
upsert('memberships', memberships)
print(json.dumps({'created': True, 'groups': [g['name'] for g in groups],
    'source_user_id': state['user_id'], 'legacy_directory_ids_required': False}, ensure_ascii=False))
