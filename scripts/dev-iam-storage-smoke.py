#!/usr/bin/env python3
"""Run only with privately prepared synthetic DEV users; no real notifications."""
import base64
import json
from pathlib import Path
import sys
import urllib.error
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[1]
STATE = ROOT / '.local-backups/2026-09-07/iam-storage-probe.json'
EVIDENCE = ROOT / 'docs/release/evidence/iam-storage-api-20260908.json'
assert sys.argv[1:] == ['--run-prepared-dev-test']
state = json.loads(STATE.read_text())
assert state['url'] == 'https://eftdfxmdiefdduksdpwg.supabase.co'
assert not state.get('complete') and not state['objects'] and not state['messages']
assert all(u['email'].startswith('groo-iam-') and u['email'].endswith('@example.invalid') for u in state['users'].values())
keys = json.loads((ROOT / '.local-backups/2026-09-07/dev-api-keys.json').read_text())
admin = next(k['api_key'] for k in keys if k.get('name') == 'service_role')
anon = next(k['api_key'] for k in keys if k.get('name') == 'anon')
for key in [admin, anon]:
    payload = key.split('.')[1]
    assert json.loads(base64.urlsafe_b64decode(payload + '=' * (-len(payload) % 4)))['ref'] == 'eftdfxmdiefdduksdpwg'
checks = []


def save():
    STATE.write_text(json.dumps(state))
    EVIDENCE.write_text(json.dumps({'project': 'eftdfxmdiefdduksdpwg', 'checks': checks, 'complete': state.get('complete', False)}, indent=2) + '\n')


def check(name, passed):
    checks.append({'check': name, 'passed': bool(passed)})
    save()
    print(name, 'PASS' if passed else 'FAIL', flush=True)
    if not passed:
        raise RuntimeError(name)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


opener = urllib.request.build_opener(NoRedirect)


def api(method, path, body=None, token=None, service=False, raw=False):
    key = admin if service else anon
    data = body if raw else json.dumps(body).encode() if body is not None else None
    headers = {'apikey': key, 'Authorization': 'Bearer ' + (token or key),
               'Content-Type': 'image/png' if raw else 'application/json', 'Prefer': 'return=representation'}
    request = urllib.request.Request(state['url'] + path, data=data, headers=headers, method=method)
    try:
        with opener.open(request, timeout=30) as response:
            status, data = response.status, response.read()
    except urllib.error.HTTPError as error:
        status, data = error.code, error.read()
    try:
        data = json.loads(data)
    except (ValueError, UnicodeDecodeError):
        pass
    return status, data


try:
    tokens = {}
    for role, user in state['users'].items():
        status, result = api('POST', '/auth/v1/token?grant_type=password', {'email': user['email'], 'password': user['password']})
        check(role + '_login', status == 200 and result.get('user', {}).get('id') == user['id'])
        tokens[role] = result['access_token']
    name = 'synthetic-iam-api-' + uuid.uuid4().hex + '.png'
    png = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=')
    state['objects'].append(name)
    save()
    status, _ = api('POST', '/storage/v1/object/iam-images/' + name, png, token=tokens['admin'], raw=True)
    check('authenticated_admin_upload_with_ownership_trigger', status in (200, 201))
    status, deleted = api('DELETE', '/storage/v1/object/iam-images', {'prefixes': [name]}, token=tokens['member'])
    check('ordinary_member_delete_denied', status == 200 and deleted == [])
    message_id = str(uuid.uuid4())
    state['messages'].append(message_id)
    save()
    status, result = api('POST', '/rest/v1/in_app_messages', {
        'id': message_id, 'church_id': 'ab410000-0000-0000-0000-000000000001',
        'title': 'Synthetic IAM API probe', 'body': '', 'type': 'announcement',
        'display_type': 'slide_up', 'target_role': 'all', 'is_active': False, 'is_deleted': False,
        'created_by': state['users']['admin']['id'],
        'image_url': state['url'] + '/storage/v1/object/public/iam-images/' + name,
    }, token=tokens['admin'])
    check('inactive_synthetic_message_created', status == 201 and len(result) == 1)
    status, deleted = api('DELETE', '/storage/v1/object/iam-images', {'prefixes': [name]}, token=tokens['coadmin'])
    check('referenced_file_preserved_for_coadmin', status == 200 and deleted == [])
    status, result = api('PATCH', '/rest/v1/in_app_messages?id=eq.' + message_id, {'image_url': None}, token=tokens['coadmin'])
    check('coadmin_replaces_message_image', status == 200 and len(result) == 1 and result[0]['image_url'] is None)
    status, deleted = api('DELETE', '/storage/v1/object/iam-images', {'prefixes': [name]}, token=tokens['coadmin'])
    check('coadmin_cleans_other_admin_replaced_image', status == 200 and len(deleted) == 1)
    status, rows = api('POST', '/storage/v1/object/list/iam-images', {'prefix': '', 'search': name, 'limit': 100}, service=True)
    check('fixture_file_removed', status == 200 and not rows)
    status, _ = api('DELETE', '/rest/v1/in_app_messages?id=eq.' + message_id, service=True)
    check('fixture_message_cleaned', status in (200, 204))
    for role, user in state['users'].items():
        status, _ = api('DELETE', '/auth/v1/admin/users/' + user['id'], service=True)
        check(role + '_synthetic_account_cleaned', status == 200)
    state['complete'] = True
    save()
except Exception as error:
    save()
    print('Stopped:', type(error).__name__, '; private state retained', flush=True)
    raise SystemExit(1)
