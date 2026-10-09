#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""운영 DB 읽기 전용 백업용 비밀번호를 로컬 비공개 파일로 저장한다."""

import getpass
import json
import os
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    target_dir = root / '.local-backups'
    target_dir.mkdir(mode=0o700, exist_ok=True)
    target_dir.chmod(0o700)
    password = getpass.getpass('GraceNote 운영 DB 비밀번호 (입력 내용은 표시되지 않습니다): ')
    if not password:
        raise SystemExit('빈 비밀번호는 저장하지 않았습니다.')
    target = target_dir / 'prod-readonly-credentials.json'
    if target.is_symlink():
        raise SystemExit('심볼릭 링크 파일에는 저장하지 않습니다.')
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, 'O_NOFOLLOW'):
        flags |= os.O_NOFOLLOW
    fd = os.open(target, flags, 0o600)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as output:
        json.dump({'project_ref': 'eejqiddsdovrabcsxznu', 'password': password}, output)
    print('로컬 비공개 파일에 저장했습니다. 비밀번호를 채팅에 보내지 마세요.')
    print('이 도구는 DB에 접속하거나 운영 설정을 변경하지 않습니다.')


if __name__ == '__main__':
    main()
