#!/usr/bin/env python3
"""네이티브 출시 설정을 로컬에서 검사한다. 비밀 값 출력·네트워크·배포 없음."""
import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def inspect_release(root, platform):
    policy = json.loads((root / 'assets/legal/service-policy.json').read_text())
    checks = {
        'public_policy_ready': policy.get('publicationReady') is True,
        'real_operator': bool(policy.get('operatorName')) and '임시' not in policy['operatorName'],
        'support_email': '@' in policy.get('supportEmail', ''),
    }
    if platform == 'android':
        properties = root / 'android/key.properties'
        values = {}
        if properties.is_file():
            for line in properties.read_text().splitlines():
                if '=' in line and not line.lstrip().startswith(('#', '!')):
                    key, value = line.split('=', 1)
                    values[key.strip()] = value.strip()
        checks['upload_key_fields'] = all(values.get(k) for k in ('storeFile', 'storePassword', 'keyAlias', 'keyPassword'))
        store = values.get('storeFile', '')
        checks['upload_keystore_exists'] = bool(store) and (root / 'android' / store).is_file()
        matches = []
        # Debug registration must never satisfy release configuration.
        for relative in ('android/app/src/release/google-services.json', 'android/app/google-services.json'):
            path = root / relative
            if path.is_file():
                config = json.loads(path.read_text())
                matches.extend(c.get('client_info', {}).get('android_client_info', {}).get('package_name')
                               for c in config.get('client', []))
                break  # Variant configuration wins over app-level configuration.
        checks['release_firebase_registration'] = 'com.gracenote.grace_note' in matches
    return checks


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=['android'], required=True)
    args = parser.parse_args()
    checks = inspect_release(ROOT, args.platform)
    print(json.dumps({'platform': args.platform, 'checks': checks,
                      'ready': all(checks.values()),
                      'scope': '로컬 필수 설정만 확인. 서명 유효성·Firebase 콘솔·APNs·실수신·공개 URL 검증은 별도.'},
                     ensure_ascii=False, indent=2))
    return 0 if all(checks.values()) else 1


if __name__ == '__main__':
    raise SystemExit(main())
