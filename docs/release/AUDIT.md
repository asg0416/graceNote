# 사전 점검과 개선 목록

기준일 2026-09-07. 전체 보안 감사 완료 보고서가 아니라 읽기 전용 사전 점검 결과다. 운영에는 어떤 변경도 적용하지 않았다.

## 우선 개선 항목

| 우선순위 | 발견 내용 | 근거 | 개선·검증 방법 |
| --- | --- | --- | --- |
| P0 | 개발 DB와 운영의 스키마·함수·배포 이력이 다름 | evidence/schema-inventory-2026-09-07.json | 개발 백업 후 운영 복원, 함수/정책/제약/행 수 대조, 외부 발송 차단 |
| P0 | 기존 개발 DB에 로그인 계정 없는 profile 30개 | 실제 개발/로컬 복원본 모두 auth.users 27, profiles 57 | 표준 복원에서 profiles_id_fkey 실패. 삭제하지 않고 백업 보존, 운영 복제본 기준 재검증 |
| P0 | 환경 변수보다 .env 값이 우선하며 Supabase URL 기본값이 운영 | lib/core/constants/app_constants.dart | 명시한 빌드 설정 우선, URL·키 묶음 검증, 개발 대상 고정 검사. 웹 배포와 Android 모두 회귀 |
| P0 | Flutter assets에 .env 포함, Gemini 키 클라이언트 전달 경로 | pubspec.yaml, lib/core/services/ai_service.dart, .github/workflows/deploy-app.yml | 앱 자산/컴파일 상수의 비밀 제거, 인증된 서버 AI 경로로 전환. 원문 저장·AI 오류 처리 유지 |
| P0 | 관리자 AI POST 두 개에 요청자 인증·권한 검증이 코드상 없음 | admin-web/src/app/api/vision/route.ts, api/ai/refine-prayers/route.ts | 외부 배포의 차단 여부는 미확인. 서버 세션 검증, 역할·입력 크기 제한, 클라이언트 호출 동시 변경, 401/403/정상 테스트 |
| P1 | person에 교회가 필수이며 삭제 CASCADE 연결 | public.people.church_id, people_church_id_fkey | 단일 현재 교회와 교회 독립 이력의 모델 분리 설계. 이력을 남기는 교회 이동 RPC·접근권한 설계 후 검증 |
| P1 | legacy FK와 호환 트리거가 여전히 실제 기록 경로에 필요 | attendance/prayer_entries/member_profiles/memberships FK | 의존 호출부터 축소. 사용 중인 테이블·과거 migration 삭제 금지. 호환 계층을 문서화하고 신규 직접 쓰기 방지 |
| P1 | 실제 계정 탈퇴 구현 없음 | 관리자 dev-tools/social-auth는 테스트 전용이며 자체 안내에 명시 | 계정 삭제·세션 회수·토큰·Storage·공유 기록·재가입까지 설계하고 개발 환경에서 검증 |
| P1 | 관리자 회원가입에서 동의를 간주하는 문구만 확인 | admin-web/src/app/register/page.tsx | 약관/개인정보/민감정보 처리 구분, 동의 시각·버전 기록과 열람 경로 |
| P1 | Android release manifest에 INTERNET 선언 없음 | android/app/src/main/AndroidManifest.xml | main manifest 선언과 merged manifest 확인. 실제 release APK에서 로그인·조회 테스트 |
| P1 | native push 초기화가 웹 전용 조건으로 종료 | lib/core/services/push_notification_service.dart | 개발용 Firebase Android 등록, 권한·토큰 갱신·백그라운드·클릭 라우팅 시험 |
| P1 | Android 도구 없음, release도 debug 서명 | flutter doctor, android/app/build.gradle | 개발 APK는 명확히 분리. 배포 서명 키 임의 생성·대체 금지. 실제 설치는 개발 DB만 사용 |
| P2 | 다수 문서가 *.md ignore로 버전 관리에서 빠짐 | .gitignore, docs/superpowers | 이번 release 문서는 추적 예외 추가. 과거 계획 전부를 무분별하게 추가하지 않음 |
| P2 | DB 감사 경고가 있으나 공개 목록 view 등은 목적 검토 필요 | Supabase security advisors | 경고만으로 view 설정을 바꾸지 말고 비로그인 가입 흐름과 공개 필드 최소화 확인 |

## 운영 데이터 기본 점검

읽기 전용 집계 결과이며 전체 데이터 무결성을 보증하지 않는다. 이름·전화번호·기도 원문은 이 보고서에 수집하지 않았다.

| 검사 | 불일치 수 |
| --- | --- |
| 현재 여러 교회에 활성 소속을 가진 person | 0 |
| person_id 없는 출석 | 0 |
| person_id 없는 기도 | 0 |
| member_profiles의 person과 연결 profile의 person 불일치 | 0 |
| 현재 people 교회와 활성 membership 교회 불일치 | 0 |

## 회귀 기준선

| 검사 | 결과 |
| --- | --- |
| Flutter 기존 테스트 | 29개 통과 |
| 관리자 src/lib 기존 테스트 | 88개 통과 |
| scripts 기존 테스트 | 6개 통과 |
| 관리자 TypeScript 검사 | 통과 |
| Flutter 전체 정적 분석 | 기존 경고·안내 포함 485건, 종료 코드 1 |
| 관리자 전체 lint | 기존 오류 67건·경고 61건, 종료 코드 1 |
| Android SDK | 없음 |
| Xcode / CocoaPods | iOS 빌드 준비 미완료 |
| 실제 Android 기기 설치·실행 | 미검증 |
| 개발 DB 복제 후 통합 테스트 | 미실행 |

단위 테스트 통과는 전체 검사 통과를 의미하지 않는다. 정적 분석과 lint의 기존 문제를 새 변경으로 생긴 문제와 구분하고, 실제 수정 경로부터 검증한다.

## 복제 전 보호 사항

운영 DB를 읽기 전용 연결로 일관된 snapshot dump한다. 개발의 기존 schema/data/auth/migration 이력도 별도 보관한다. 사용자 정의 스키마뿐 아니라 Storage metadata와 객체 파일, Auth 설정, OAuth redirect, Edge Function 소스/환경변수, cron 및 DB webhook은 서로 다른 자원이다. DB만 복사하고 전체 서버 복제 완료라고 표시하지 않는다.

운영에서 가져온 cron·webhook의 운영 URL, 푸시 토큰, SMS·메일 설정은 개발에서 실행되지 않게 차단한다. 개발 수신 경로와 운영 수신 경로를 구분한 예외 목록을 문서화한다. 운영과 동일한 비즈니스 데이터·스키마 재현과 발송 안전을 동시에 검증한다.

## 레거시 정리 원칙

기존 적용 migration은 감사·재현 이력이다. 오래되었다고 삭제하지 않는다. 현재 RPC가 legacy 테이블을 호환 저장하는 경우 이를 숨기지 말고 소유 경로를 명시한다. 분석되지 않은 옛 SQL을 일괄 실행하지 않는다. 운영 개별 인물 보정 SQL을 새 환경에 재적용하지 않는다. baseline 재구성이 필요하면 전체 복원과 fresh replay 검증 후 별도 결정한다.
