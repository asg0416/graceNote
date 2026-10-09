# 개발 DB 백업·복제 준비 기록

기준일: 2026-09-07. DB 백업 자체는 읽기 전용으로 수행했다. 이후 Storage 다운로드 CLI에서 운영 임시 로그인 역할 발급이 발생했으며 중단 후 영향 확인을 수행했다. [경위와 확인 결과](INCIDENT-2026-09-07.md)를 반드시 함께 읽는다. 운영 비밀번호 재설정·서비스 데이터 수정·배포는 실행하지 않았다.

## 보존한 항목

- 개발 스키마: `.local-backups/2026-09-07/dev-schema-before.sql`
- 개발 전체 DB archive: `.local-backups/2026-09-07/dev-full-before.dump`
- archive 목록: `.local-backups/2026-09-07/dev-full-before.contents`
- 백업 해시 및 상태: `.local-backups/2026-09-07/dev-backup-manifest.json`
- 개발 서버 함수 6개: `.local-backups/2026-09-07/dev-functions/`

백업 디렉터리는 Git에서 제외하고 상위 디렉터리는 0700, DB 백업 파일은 0600으로 제한했다. DB archive에는 테이블 데이터 항목 81개, 함수 항목 324개, 정책 71개, 트리거 49개가 있다. public 외 관리 스키마도 포함되어 이전 public-only 목록보다 수가 많다.

SHA-256: `a8c6e97319a6e013b2b73d0c42d7ebbada287e3780de2740e21c81aba96563d7`

이것은 DB와 서버 함수 소스의 로컬 백업이다. Storage 객체 바이트와 Auth/프로젝트 설정, 서버 비밀키 값의 전체 백업이 완료된 상태는 아니다. 로컬 장치 손실에 대비한 별도 보관도 필요하다.

## 원본 개발 DB의 무결성 문제

| 검사 | 원본 개발 | 로컬 복원본 |
| --- | --- | --- |
| auth.users | 27 | 27 |
| public.profiles | 57 | 57 |
| 계정 없는 profile | 30 | 30 |

원본의 `profiles_id_fkey`는 validated 상태로 표시되지만 실제 고아 profile이 있다. 발생 원인은 아직 확정하지 않았다. 단순 백업 누락으로 판단하거나 30개를 자동 삭제하지 않는다.

표준 복원은 `profiles_id_fkey`를 다시 생성할 때 실패했다. 원본 데이터를 모두 보존하는 로컬 호환 복원 검증에서는 이 제약 하나만 별도 취급한다. 이 예외를 원격 개발이나 운영에 적용하지 않았다.

호환 복원은 성공했다. public/auth/storage/supabase_migrations의 주요 테이블 69개 모두 원본과 행 수가 일치했다. 검증 복원에서는 소유권·권한 재적용을 제외했으므로 완전한 권한 복원 성공으로 해석하지 않는다. 원본 고아 데이터 30개와 제외된 외래키는 후속 정합성 검증 대상이다.

## 안전한 로컬 검증

검증용 컨테이너는 `groo-restore-check-20260907`, 네트워크는 `none`이다. 운영 사용자에게 발송될 수 있는 네트워크 접근이나 포트를 제공하지 않는다. 실패한 복원본은 이 작업에서 만든 임시 컨테이너만 재생성했다.

검증은 DB 초기화가 완전히 끝난 후 진행한다. 초기 bootstrap의 임시 PostgreSQL에 `pg_isready`가 성공해도 초기화 종료 시 연결이 끊길 수 있으므로 완료 로그와 readiness를 함께 확인한다.

## 운영 백업 및 로컬 복원 완료

기존 운영 비밀번호와 명시적 읽기 전용 연결로 운영 DB archive를 보존했다. `.local-backups/2026-09-07/prod-full-readonly.dump`의 SHA-256은 `3c41184e0ef4ac41271f37a70ce2480589df946c5225dfa57fb5f691af2c79dc`이다. 운영 서버 함수 5개 소스도 보존했다. 운영 비밀번호 재설정은 하지 않았다.

운영 archive를 네트워크 없는 `groo-prod-clone-20260907`에 복원했다. 플랫폼 확장 기능은 로컬 기본 설치를 유지하고 public/auth/storage/supabase_migrations 스키마를 복원했다. 기존 개발 백업 복원본에 운영 자료로 교체하는 절차도 단일 트랜잭션으로 시험했다. 업무 테이블 38개 전체 행의 JSON 정렬 해시와 public/storage 정책을 비교했다. 의도한 차이는 `app_config`, `fcm_tokens`, `notify_on_event()`뿐이었다.

## Storage 실제 파일 백업

운영 인증 역할을 사용하는 CLI 대신 공개 객체 URL에 HTTP GET만 수행했다. 백업 객체마다 DB 메타데이터의 크기와 일치하는지 확인하고 SHA-256을 기록했다.

| 대상 | 실제 백업 성공 | 합계 바이트 | 원본 파일 누락 |
| --- | ---: | ---: | ---: |
| 운영 | 48 | 40,853,885 | 0 |
| 기존 개발 | 35 | 66,691,926 | 39 |

기존 개발의 avatars 6개와 inquiry_images 33개는 DB 목록에는 있으나 원본 Storage가 `NoSuchKey`를 반환했다. 작업에서 삭제한 파일이 아니며, 존재하지 않는 바이트는 백업할 수 없다. 해당 목록과 HTTP 응답을 비공개 manifest에 보존했다. 운영 백업에는 이 경로의 원본 파일이 있다.

파일과 manifest는 `.local-backups/2026-09-07/{prod,dev}-storage-http/` 및 `{prod,dev}-storage-manifest.json`에 보관한다. 백업은 개인정보를 포함하므로 Git에 추가하지 않는다.

## 개발 복제의 의도적 안전 차이

- 운영 Auth 세션·refresh token·일회성 인증 코드를 복사하지 않는다. 계정 및 identity는 유지한다.
- 개발 기존 계정 삭제 시 연결된 세션이 함께 제거되도록 FK 트리거가 활성화된 상태로 처리한다. 데이터 COPY 구간에서만 트리거를 일시 비활성화한다.
- FCM 기기 토큰과 SMS 인증 코드를 개발에 남기지 않는다.
- `app_config.edge_function_base_url`은 개발 주소로 바꾸고 DB 알림 트리거는 개발 전용 무발송 상태로 둔다.
- 운영 archive 원본은 변경하지 않는다. 인증 공급자 설정·서버 비밀값까지 복제 완료한 것으로 간주하지 않는다.

원격 개발 복원과 API 검증은 별도 완료 기록이 필요하다. 운영 복제가 끝나기 전에는 서비스 코드 수정과 운영 배포를 하지 않는다.
