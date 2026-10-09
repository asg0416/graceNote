# 네이티브 알림 출시 설정

2026-10-08 코드 점검 기준. 운영 설정이나 발송을 변경하지 않았다.

## 이번에 정리한 문제

- 웹 배포 workflow가 Firebase 소스를 웹 전용으로 덮어쓰던 단계를 제거했다.
- 기존 웹 푸시 worker URL은 종료용 worker로 유지한다. 업데이트되면 해당 구독과 등록만 해제한다. Flutter 앱 캐시나 다른 worker를 삭제하지 않는다.
- 앱은 추적 가능한 `lib/core/config/native_firebase_options.dart`를 사용한다. 과거 Git 제외 파일의 존재에 의존하지 않는다.
- iOS는 APP_ENV에 따라 개발/출시 Bundle ID를 구분한다. 누락된 설정과 웹 앱 ID는 거부한다. 실제 Firebase 앱 등록과 Bundle ID 일치는 콘솔에서 별도로 확인한다.

## Android에 필요한 파일

현재 `android/app/src/debug/google-services.json`에는 개발 패키지만 있다. 출시에 사용할 Firebase Android 앱의 패키지는 `com.gracenote.grace_note`다.

1. 해당 등록에서 받은 설정을 `android/app/src/release/google-services.json`에 둔다. 개발용 파일을 복사해 패키지명만 고치면 안 된다.
2. 기존 Play 앱의 업로드 키를 확인한 후 `android/key.properties`에 로컬 경로와 서명 설정을 넣는다.
3. `python3 scripts/check-native-release-config.py --platform android`로 필수 설정을 확인한다. 현재 공개 정책과 출시 키·Firebase 설정 미완료로 실패하는 것이 정상이다.

이 검사는 서명의 유효성, 배포 인증서와 OAuth 등록의 일치, 실제 수신까지 보증하지 않는다.

## iOS 빌드 설정

각 환경의 Firebase Apple 앱 등록에서 받은 값을 비공개 빌드 JSON에 넣는다. 필드는 `APP_ENV`, `FIREBASE_IOS_API_KEY`, `FIREBASE_IOS_APP_ID`, `FIREBASE_MESSAGING_SENDER_ID`, `FIREBASE_PROJECT_ID`, 선택적인 `FIREBASE_STORAGE_BUCKET`이다.

- development: `com.gracenote.graceNote.dev`
- production: `com.gracenote.graceNote`

출시용 Apple 앱 등록·APNs 인증·배포 서명·App Group 연결이 실제로 일치해야 한다. 코드 설정을 추가한 것만으로 실수신 완료로 판정하지 않는다. 시뮬레이터 검증은 기기의 APNs 수신 검증을 대신하지 않는다. [Firebase 공식 설정 안내](https://firebase.google.com/docs/flutter/setup).

## 최종 기기 검증

가상 성도·가상 기도문과 사용자 소유 개발 기기만 사용한다. 복제된 실제 성도의 알림을 발송하지 않는다.

| 알림 | 확인할 동작 |
| --- | --- |
| 기도 최초 등록·수정 | 대상 조원만 수신, 반복 제출 중복 방지, 해당 기도 화면 이동 |
| 출석·기도 미제출 | 설정 시간에 미제출 조장만 안내, 완료한 조는 제외 |
| 새가족 등반 예정 | 해당 관리자·새가족 조장만 수신 |
| 공지 | 공개 범위의 대상자만 수신, 공지 화면 이동 |

각 유형에서 전경·백그라운드 수신과 클릭을 구분한다. 권한 거부·로그아웃 후 등록 해제도 확인한다. DEV 스케줄러 dry-run을 전체 발송으로 바꾸지 말고 허용된 테스트 기기만 대상으로 검증한다.
