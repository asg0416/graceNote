#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""설치된 관리자 패키지의 고지 원문을 수집한다. 배포 의무 판정은 별도다."""
import hashlib
import json
import os
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ADMIN = ROOT / 'admin-web'
lock_path = ADMIN / 'package-lock.json'
lock = json.loads(lock_path.read_text())
entries, absent, mismatches, not_installed_supplemental = [], [], [], []
sections = ['그루 관리자 웹 — 제3자 소프트웨어 고지\n'
            '설치된 의존성과 잠금파일에 고정된 선택 플랫폼 패키지의 고지를 포함합니다. '
            '이 목록이 모든 패키지가 브라우저로 전달됨을 뜻하지는 않습니다.\n']
pattern = re.compile(r'^(licen[cs]e|notice|copying|copyright)([._-].*)?$', re.I)
# These installed versions embed the full grant/disclaimer in their README.
# Other README links/one-line SPDX labels must not count as full notice text.
embedded_notices = {
    ('imurmurhash', '0.1.4'): ('README.md', 'Copyright (c) 2013 Gary Court, Jens Taylor'),
    ('esrecurse', '4.3.0'): ('README.md', '### License'),
}
supplement_root = ROOT / 'docs/release/licenses'
supplements = {}
for source in json.loads((supplement_root / 'supplemental-notices.json').read_text()):
    path = (supplement_root / source['file']).resolve()
    if supplement_root.resolve() not in path.parents:
        raise ValueError('보완 고지 경로가 허용된 폴더 밖을 가리킵니다.')
    raw = path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != source['sha256']:
        raise ValueError('보완 고지 원문의 검증된 해시가 바뀌었습니다: ' + source['id'])
    for package in source['packages']:
        key = (package['name'], package['version'])
        if key in supplements:
            raise ValueError('보완 고지의 패키지·버전이 중복됩니다.')
        supplements[key] = (source, raw.decode('utf-8'))


def package_name_from_relative(relative):
    parts = Path(relative).parts
    node_modules = [index for index, part in enumerate(parts) if part == 'node_modules']
    if not node_modules:
        return None
    index = node_modules[-1] + 1
    if index >= len(parts):
        return None
    if parts[index].startswith('@') and index + 1 < len(parts):
        return parts[index] + '/' + parts[index + 1]
    return parts[index]


for relative, pinned in sorted(lock['packages'].items()):
    if not relative:
        continue
    directory = (ADMIN / relative).resolve()
    if ADMIN not in directory.parents:
        raise ValueError('패키지 경로가 관리자 저장소 밖을 가리킵니다.')
    manifest = directory / 'package.json'
    if not manifest.exists():
        absent.append({'path': relative, 'optional': bool(pinned.get('optional'))})
        package_name = package_name_from_relative(relative)
        supplemental = supplements.get((package_name, pinned.get('version')))
        if pinned.get('optional') and supplemental:
            source, content = supplemental
            package_record = {
                'name': package_name,
                'version': pinned.get('version'),
                'license': pinned.get('license'),
                'path': relative,
                'notice': 'upstream:' + source['file'],
                'sha256': source['sha256'],
                'source_url': source['source_url'],
                'revision': source['revision'],
                'scope': source['scope'],
            }
            not_installed_supplemental.append(package_record)
            sections.append('\n' + '=' * 72 + '\n' + package_name + '@' + str(pinned.get('version'))
                            + '\n[잠금파일 고정·감사 호스트 미설치 플랫폼 패키지 고지]\n'
                            + source['source_url'] + '\n\n' + content + '\n')
        continue
    package = json.loads(manifest.read_text())
    name, version = package['name'], package['version']
    if version != pinned.get('version'):
        mismatches.append({'name': name, 'installed': version, 'locked': pinned.get('version')})
    notices = []
    # Vendored code (e.g. next/dist/compiled) has its own notices. Nested npm
    # dependencies are visited through their own lock entries instead.
    for parent, dirs, files in os.walk(directory, followlinks=False):
        dirs[:] = sorted(d for d in dirs if d not in ('node_modules', '.git'))
        for filename in sorted(files):
            if not pattern.match(filename):
                continue
            path = Path(parent) / filename
            if directory not in path.resolve().parents:
                raise ValueError('고지 파일이 패키지 밖을 가리킵니다.')
            raw = path.read_bytes()
            content = raw.decode('utf-8')
            source = str(path.relative_to(directory))
            notices.append({'path': source, 'sha256': hashlib.sha256(raw).hexdigest()})
            sections.append('\n' + '=' * 72 + '\n' + name + '@' + version
                            + '\n' + source + '\n\n' + content + '\n')
    embedded = embedded_notices.get((name, version))
    if not notices and embedded:
        filename, start = embedded
        content = (directory / filename).read_text()
        content = content[content.index(start):]
        notices.append({'path': filename + ' [license section]',
                        'sha256': hashlib.sha256(content.encode()).hexdigest()})
        sections.append('\n' + '=' * 72 + '\n' + name + '@' + version
                        + '\n' + filename + ' [license section]\n\n' + content + '\n')
    # Exact-version repository notices supplement packaging omissions only.
    # Never substitute a current/latest license for an older locked version.
    supplemental = supplements.get((name, version))
    if not notices and supplemental:
        source, content = supplemental
        notices.append({'path': 'upstream:' + source['file'],
                        'sha256': source['sha256'], 'source_url': source['source_url'],
                        'revision': source['revision'], 'scope': source['scope']})
        sections.append('\n' + '=' * 72 + '\n' + name + '@' + version
                        + '\n' + source['source_url'] + '\n\n' + content + '\n')
    entries.append({'name': name, 'version': version, 'path': relative,
                    'license': package.get('license', pinned.get('license')),
                    'dev': bool(pinned.get('dev')), 'notices': notices})
for name in ['Pretendard-OFL.txt', 'SEED-Design-LICENSE.txt', 'SEED-Design-NOTICE.txt']:
    sections.append('\n' + '=' * 72 + '\n' + name + '\n\n'
                    + (ROOT / 'assets/licenses' / name).read_text() + '\n')
if mismatches:
    raise ValueError('설치 버전과 잠금파일 불일치: ' + json.dumps(mismatches))
missing = [{'name': e['name'], 'version': e['version'], 'license': e['license']}
           for e in entries if not e['notices']]
notice_output = ''.join(sections)
report = {'lock_sha256': hashlib.sha256(lock_path.read_bytes()).hexdigest(),
          'packages': entries, 'not_installed': absent, 'missing_notice_files': missing,
          'not_installed_supplemental_notices': not_installed_supplemental,
          'notice_output_sha256': hashlib.sha256(notice_output.encode('utf-8')).hexdigest(),
          'scope': '설치된 패키지 원문과 보완 등록된 미설치 optional 패키지 고지 수집; 최종 배포물·법적 의무는 별도 검토'}
(ADMIN / 'public/third-party-notices.txt').write_text(notice_output)
(ROOT / 'docs/release/evidence/admin-license-notices.json').write_text(
    json.dumps(report, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'installed_packages': len(entries), 'notice_files': sum(len(e['notices']) for e in entries),
                  'missing_notice_files': missing, 'not_installed': len(absent),
                  'not_installed_supplemental_notices': len(not_installed_supplemental),
                  'total_notice_records': sum(len(e['notices']) for e in entries) + len(not_installed_supplemental)}, ensure_ascii=False))
