#!/usr/bin/env python3
"""개발 APK의 환경·정책·고지 패키징 검사. 설치/네트워크 요청은 하지 않는다."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DEV_HOST = b'eftdfxmdiefdduksdpwg.supabase.co'
PROD_HOST = b'eejqiddsdovrabcsxznu.supabase.co'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apk', type=Path, required=True)
    parser.add_argument('--aapt', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    badging = subprocess.check_output([str(args.aapt), 'dump', 'badging', str(args.apk)], text=True)
    checks = {
        'development_package': "package: name='com.gracenote.grace_note.dev'" in badging,
        'development_label': "application-label:'그루 개발'" in badging,
        'debuggable': 'application-debuggable' in badging,
        'internet_permission': "uses-permission: name='android.permission.INTERNET'" in badging,
    }
    asset_checks = {}
    with zipfile.ZipFile(args.apk) as archive:
        names = archive.namelist()
        checks['no_dotenv_asset'] = not any(Path(n).name == '.env' or Path(n).name.startswith('.env.') for n in names)
        runtime_files = [n for n in names if n.endswith(('kernel_blob.bin', 'libapp.so'))]
        checks['compiled_runtime_present'] = bool(runtime_files)
        found_dev, found_prod = False, False
        for name in runtime_files:
            data = archive.read(name)
            found_dev |= DEV_HOST in data
            found_prod |= PROD_HOST in data
        checks['development_host_in_runtime'] = found_dev
        checks['no_production_host_in_runtime'] = not found_prod
        for source in [ROOT / 'assets/legal/service-policy.json', *sorted((ROOT / 'assets/licenses').glob('*.txt'))]:
            asset_name = 'assets/flutter_assets/' + source.relative_to(ROOT).as_posix()
            expected = source.read_bytes()
            present = asset_name in names
            actual = archive.read(asset_name) if present else b''
            asset_checks[source.relative_to(ROOT).as_posix()] = {
                'present': present, 'matches_source': present and actual == expected,
                'sha256': hashlib.sha256(actual).hexdigest() if present else None,
            }
    checks['policy_and_notices_match_source'] = all(x['matches_source'] for x in asset_checks.values())
    with args.apk.open('rb') as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    result = {
        'apk': str(args.apk), 'sha256': digest.hexdigest(), 'bytes': args.apk.stat().st_size,
        'checks': checks, 'assets': asset_checks,
        'passed': all(checks.values()),
        'scope': '개발 debug APK의 패키징 검사. 전체 비밀 탐지·실행 연결·기기 기능·출시 서명 검증을 대신하지 않는다.',
    }
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps({'passed': result['passed'], 'checks': checks}, ensure_ascii=False))
    return 0 if result['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
