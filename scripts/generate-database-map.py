#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""검증된 DEV 메타데이터로 읽기 전용 DB 지도를 재생성한다. 네트워크/DB 쓰기 없음."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
release = root / 'docs/release'
snapshot = json.loads((release / 'evidence/dev-schema-current.json').read_text())
previous = {x['name']: x for x in json.loads((release / 'evidence/database-domain-catalog.json').read_text())}
descriptions = {
    'account_admin_scopes': ('사람·계정', '관리자 담당 범위', '계정마다 교회 전체 또는 담당 부서의 관리자 권한을 저장한다. 교회 전체·부서 목회자·부서 임원을 구분하며, 성도의 소속 이력과 분리한다.'),
    'person_department_details': ('사람·계정', '부서별 성도 상세정보', '사람과 부서마다 하나의 상세정보를 저장한다. 가족·배우자·자녀·관리 메모를 다른 부서로 자동 복사하지 않는다. 이름·전화·생일·사진은 people에서 관리한다.'),
    'department_transfers': ('조직·시즌', '졸업자 대기 묶음', '같은 교회의 출발 부서와 졸업 연도별 묶음. 새 부서가 전체 또는 일부 인원을 받아올 수 있다.'),
    'department_transfer_members': ('조직·시즌', '졸업자별 인수 이력', '졸업한 사람과 새 부서의 소속을 연결한다. 사람을 복제하지 않고 인수 완료 내역을 남긴다.'),
    'weekly_joint_groups': ('기도·출석', '해당 주 합조', 'A조장이 B조 기록을 대신 작성하는 주차별 연결. 출석과 기도는 원래 B조 기록으로 유지한다.'),
    'personal_devotions': ('기도·출석', '나만의 기도·말씀 메모', '교회 소속과 별개로 본인만 사용하는 개인 기록. 계정 탈퇴 시 삭제하며 공동체 기도와 분리한다.'),
    'personal_devotion_prayer_days': ('기도·출석', '날짜별 기도 표시', '개인 기도제목마다 한국 날짜 기준 하루 한 번 표시한다. 여러 날의 기도 기록을 누적하며 중복 클릭을 막는다.'),
    'people': ('사람·계정', '사람의 기준 ID', '교회와 별개로 유지하는 person ID. church_id는 빈 값을 허용하는 호환 캐시이며 소속의 기준은 memberships다.'),
    'profiles': ('사람·계정', '로그인 계정', '인증 계정과 person을 연결한다. 연결된 교회 명부와 같은 person인지 서버가 검증한다. 로그인 계정과 교회 명부는 별개다.'),
    'service_policy_versions': ('정책·계정 삭제', '정책 버전', '공통 정책 문서의 현재 버전, 최소 직접 가입 연령 14세, 초안/공개 상태. 실제 운영자 설정은 공통 정책 JSON에서 관리한다.'),
    'user_policy_consents': ('정책·계정 삭제', '본인의 동의 이력', '연령 확인·필수 약관/개인정보·선택 민감정보/AI 동의를 버전과 서버 시각으로 추가 기록한다. 본인 이력만 조회할 수 있다.'),
    'account_deletion_requests': ('정책·계정 삭제', '탈퇴 요청 상태', '본인의 접수·권한 이관 확인·처리·취소 상태. 개발 서버 삭제 처리기는 설치되어 합성 계정 삭제를 검증했으며, 실제 운영 정책 공개와 파일 캐시 검증은 남아 있다.'),
}
sources = []
for folder in ['lib', 'admin-web/src', 'supabase/functions']:
    for path in (root / folder).rglob('*'):
        if path.is_file() and path.suffix in ['.dart', '.ts', '.tsx']:
            sources.append((str(path.relative_to(root)), path.read_text(errors='replace')))
catalog = []
for table in snapshot['tables']:
    old = previous.get(table['name'], {})
    area, title, description = descriptions.get(table['name'], (old.get('area', '기타'), old.get('title', table['name']), old.get('description', table['description'] or '설명 검토 필요')))
    catalog.append({**table, 'area': area, 'title': title, 'description': description,
                    'references': [name for name, source in sources if table['name'] in source]})
area_order = ['사람·계정', '조직·시즌', '기도·출석', '정책·계정 삭제', '호환 구조']
person_order = ['people', 'profiles']
catalog.sort(key=lambda x: (area_order.index(x['area']) if x['area'] in area_order else len(area_order), person_order.index(x['name']) if x['name'] in person_order else len(person_order), x['name']))
(release / 'evidence/database-domain-catalog.json').write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + '\n')
template = (release / 'database-map.template.html').read_text()
data = json.dumps(catalog, ensure_ascii=False).replace('<', '\\u003c')
(release / 'DATABASE_MAP.html').write_text(template.replace('__CATALOG__', data).replace('__TABLE_COUNT__', str(len(catalog))).replace('__SNAPSHOT_DATE__', snapshot['date']))
print('DB 지도 갱신: %d개 public 테이블, 실제 행 데이터 미포함' % len(catalog))
