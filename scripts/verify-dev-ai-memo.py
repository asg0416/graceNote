#!/usr/bin/env python3
"""Explicitly authorized synthetic AI probe; never reads community records."""
import argparse
import json
from pathlib import Path
import urllib.request
import urllib.error

ROOT = Path(__file__).resolve().parents[1]
DEV = 'https://eftdfxmdiefdduksdpwg.supabase.co'

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--send-synthetic', action='store_true', required=True)
    args = parser.parse_args()
    if not args.send_synthetic:
        raise SystemExit('Explicit synthetic probe opt-in required')
    config = json.loads((ROOT / '.local-backups/android-dev-build.json').read_text())
    account = json.loads((ROOT / '.local-backups/2026-09-07/dev-master-test-account.json').read_text())
    assert config['SUPABASE_URL'] == DEV
    assert account['project_ref'] == 'eftdfxmdiefdduksdpwg'
    headers = {'apikey': config['SUPABASE_ANON_KEY'], 'Content-Type': 'application/json'}

    def request(path, body=None, extra=None):
        req = urllib.request.Request(DEV + path, headers={**headers, **(extra or {})},
            data=None if body is None else json.dumps(body).encode())
        try:
            with urllib.request.urlopen(req, timeout=45) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read())

    status, auth = request('/auth/v1/token?grant_type=password',
                           {'email': account['email'], 'password': account['password']})
    if status != 200:
        raise SystemExit('Synthetic login failed: HTTP ' + str(status))
    assert auth['user']['id'] == account['user_id']
    headers['Authorization'] = 'Bearer ' + auth['access_token']
    status, rows = request('/rest/v1/user_policy_consents?select=policy_version,age_confirmed,terms_accepted,privacy_accepted,sensitive_accepted,ai_accepted&user_id=eq.' + account['user_id'] + '&order=recorded_at.desc&limit=1')
    assert status == 200 and rows
    original = rows[0]
    consent = {'p_version': original['policy_version'], **{'p_' + k: v for k, v in original.items() if k != 'policy_version'}}
    try:
        status, _ = request('/rest/v1/rpc/record_policy_consents', {**consent, 'p_ai_accepted': True})
        assert status == 200, 'Synthetic consent setup failed'
        blocked_status, blocked = request('/functions/v1/ai-generate', {})
        assert blocked_status == 503 and blocked.get('error') == 'development_ai_delivery_disabled'
        status, result = request('/functions/v1/ai-generate', {}, {'x-groo-ai-probe': 'memo-v1'})
        evidence = {'project': 'GraceNote-dev', 'normal_request_still_blocked': True,
                    'probe_http_status': status, 'synthetic_only': True}
        if status == 200:
            parts = result.get('candidates', [{}])[0].get('content', {}).get('parts', [])
            text = ''.join(p.get('text', '') for p in parts if not p.get('thought'))
            matches = json.loads(text)['matches']
            evidence['matched_names'] = sorted(m['name'] for m in matches)
            evidence['nonempty_prayers'] = all(m.get('prayer', '').strip() for m in matches)
            evidence['passed'] = evidence['matched_names'] == ['가상바다', '가상하늘'] and evidence['nonempty_prayers']
        else:
            evidence['error_code'] = result.get('error', 'unknown')
            evidence['passed'] = False
        out = ROOT / 'docs/release/evidence/dev-ai-synthetic-probe-20260914.json'
        out.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps(evidence, ensure_ascii=False))
    finally:
        status, _ = request('/rest/v1/rpc/record_policy_consents', consent)
        if status != 200:
            raise SystemExit('Synthetic consent restore failed')

if __name__ == '__main__':
    main()
