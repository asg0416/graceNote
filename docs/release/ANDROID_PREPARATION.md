# Android 출시 준비 상태

정리일: 2026-09-22. 첫 출시 범위와 필수 점검은 [첫 Android 출시 준비](FIRST_ANDROID_RELEASE.md)를 기준으로 한다.

## 확인된 상태

- Android 개발 앱 빌드·기기 설치 성공 기록이 있다. 최신 통합 시험 기록은 9월 14일이며, 오늘 전체 실기기 시험을 다시 했다는 의미는 아니다.
- 개발 패키지는 `com.gracenote.grace_note.dev`, 이름은 **그루 개발**이다. 출시 패키지는 `com.gracenote.grace_note`, 이름은 **그루**다.
- 소스 버전은 `1.9.0+18`이다. 기존 스토어 등록 이력이 있으면 업로드 전 사용하지 않은 증가한 버전 번호로 변경해야 한다.
- Android Firebase 초기화·알림 권한·토큰 등록과 승인받은 개발 기기 1대의 알림 수신 확인 기록이 있다. 백그라운드·알림 클릭·출시 서명 빌드에서의 최종 검증은 남아 있다.
- 기도/보관 반응과 공간 전환 모달 수정은 자동 시험을 통과했다. 최신 수정 후 해당 버튼의 실기기 최종 확인은 남아 있다.

## 출시 서명 설정

`android/key.properties.example`을 참고해 Git에서 제외되는 `android/key.properties`에 업로드 키 정보를 설정한다. 키 파일도 비공개 경로에 둔다. 기존 Play 앱이면 기존 업로드 키를 확인하고 재사용한다. 임의로 새 키를 만들어 대체하지 않는다.

`storeFile`은 절대 경로 또는 `android` 폴더 기준 상대 경로다. `storePassword`, `keyAlias`, `keyPassword`도 필요하다. 비밀번호나 키를 문서·채팅·Git에 넣지 않는다.

`release`는 업로드 서명 설정을 사용하며, 키 정보 또는 파일이 없으면 `preReleaseBuild` 단계에서 실패한다. `debug`는 키 없이 기존 개발 패키지로 빌드한다. 키 존재 검사만으로 비밀번호의 유효성·Play 등록 키 일치가 확인되지는 않는다. 실제 AAB 생성·검증이 필요하다.

## 개발 앱 재현

현재 호스트에서는 아래 설정을 사용한다. 개발 환경 설정 JSON에는 개발용 공개 클라이언트 키만 넣고 서버 비밀 키는 넣지 않는다.

```sh
ANDROID_HOME=/opt/homebrew/share/android-commandlinetools \
JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
/opt/homebrew/share/flutter/bin/flutter build apk --debug --no-pub \
  --dart-define-from-file=.local-backups/android-dev-build.json

python3 scripts/verify-android-dev-artifact.py \
  --apk build/app/outputs/flutter-apk/app-debug.apk \
  --aapt /opt/homebrew/share/android-commandlinetools/build-tools/36.0.0/aapt \
  --output docs/release/evidence/android-dev-artifact-current.json
```

이 검사는 개발 패키지와 환경 혼입 여부를 확인하기 위한 것이며 release AAB의 합격 판정에 사용하지 않는다. 출시 AAB는 최종 환경 설정·Firebase 패키지·서명·정책 안내를 확정한 뒤 별도로 빌드한다. 현재 운영 환경 접근이나 배포를 승인하는 문서가 아니다.

## 남은 배포 검사

- 기존 앱 위 업데이트 시 로그인과 기록 유지, 로그인 콜백과 개발/출시 앱 구분.
- 성도·조장·관리자 실제 사용 및 통신 실패·사진 선택 취소·백그라운드 복귀.
- 최종 서버 코드와 DB 변경 파일의 일치, 탈퇴·개인 기록 접근 권한.
- 서명된 AAB, 공개 운영 정보와 개인정보·계정 삭제 URL, Play Console 제출 자료.
- 내부 테스트와 계정에 요구되는 비공개 테스트. 외부 테스트에 개발 DB의 복제된 실제 데이터를 노출하지 않도록 환경 분리.

첫 출시는 Android와 기존 웹을 대상으로 준비한다. iOS 설정과 기기 검증은 별도 후속 출시로 관리한다.
