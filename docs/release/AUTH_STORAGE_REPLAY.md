# Auth·Storage 데이터 및 새 교회 구분 값 검증

2026-09-08. 기존 로컬 백업에서 Auth/Storage 데이터를 읽어 비공개 파일로 추출한 뒤, 네트워크가 차단된 `groo-person-replay-20260908-v2`와 비교했다. 운영 접속·DEV 쓰기·실제 발송은 하지 않았다.

## 결과

Auth/Storage **31개 테이블**의 기존 COPY 행 값이 모두 일치했다. 행 순서 차이는 제외하고 중복 행 개수까지 비교했다. 계정 38개·인증 연결 38개·세션 75개·Storage 버킷 3개·객체 메타데이터 48개를 포함한다. 비밀번호 해시나 세션/토큰 원문은 보고서에 넣지 않았다.

person 전환에서 추가된 `member_profiles.church_id` 161행과 `person_identifiers.church_id` 311행, 합계 **472행**도 원본 명부·계정·인물의 교회 구분 근거와 일치했다. 현재 교회 값을 임의로 입력하거나 이름·전화번호로 추정하지 않았다.

새 정책 버전·최소 연령 14·공개 준비 false 설정이 앱/관리자 공통 JSON과 일치했다. 새 동의·탈퇴 접수·전화 인증 근거·AI 제한 카운터·교회 이동 감사 테이블에는 합성 시험 잔여 행이 없었다.

## 증거

- `scripts/compare-replay-auth-storage.py`: 지정된 격리 로컬 DB만 읽기 비교, 출력은 개수·일치 여부만.
- `scripts/compare-person-replay-data.py`: 원본 public 데이터와 추가 교회 구분 값 검증.
- `evidence/person-replay-auth-storage-data-20260908.json`: 31개 테이블 결과.
- `evidence/person-replay-source-data-comparison-20260908.json`: 교회 구분 472행 근거 대조.
- `evidence/person-replay-new-state-20260908.json`: 정책·새 테이블 잔여 개수.
- `evidence/person-replay-auth-context-verification-20260908.json`: 요약.

## 완료로 확대하지 않는 범위

세션 행이 같다는 사실이 실제 세션 토큰의 유효성이나 로그인·갱신 API 검증을 뜻하지 않는다. 이 재현본은 DB 컨테이너이며 Auth/Storage API 서버를 실행하지 않았다. 실제 Storage 파일 다운로드·해시 검증, Auth 제공자/JWT 설정, 새 서비스의 가입·갱신·탈퇴·재가입, 시퀀스와 전체 역할/서비스 설정 검증은 별도로 남아 있다.

탈퇴 처리기 활성화는 승인 대기 중인 별도 단계이며 여기서 설치·활성화하지 않았다. 최종 마이그레이션 및 person 쓰기 방향 통합도 아직 완료하지 않았다.
