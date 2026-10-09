# iOS 코드 준비와 기기 검증 상태

## 2026-10-08 출시 설정 수정

- Git에서 제외된 `firebase_options.dart` 대신 추적 가능한 `NativeFirebaseOptions`를 사용한다. 개발뿐 아니라 production 환경의 iOS 등록 설정도 받을 수 있게 수정했다.
- 누락된 값·웹 앱 ID·지정되지 않은 환경을 거부하는 새 시험 3개와 기존 알림·토큰 시험을 포함해 15개 통과. 변경 후 iOS 시뮬레이터 빌드 성공.
- 실제 출시용 Firebase Apple 앱 등록·APNs·배포 서명·실수신은 확인해야 한다. [설정과 확인 순서](NATIVE_PUSH_RELEASE.md).

## 2026-09-26 후속 실기기 결과

- 개발용 Bundle ID `com.gracenote.graceNote.dev`의 Profile 앱과 위젯을 Apple 팀 `7D643BY9R6`으로 서명해 본인 iPhone 16 Pro에 설치했다. 홈 아이콘 이름은 기존 앱과 구분되도록 `그루 개발`이다.
- 첫 화면 전에 Firebase 알림 초기화를 기다리던 경로를 첫 Flutter 프레임 이후로 옮겼다. 사용자가 새 개발 앱의 정상 화면 표시를 확인했다. 기존 Debug 앱은 Xcode/Flutter 도구 없이 홈 화면에서 실행할 수 없으므로 실기기 검증은 Profile 앱으로 한다.
- 이는 **개발 앱 실행 확인**이다. iOS 위젯의 홈 화면 상호작용, APNs/FCM 푸시 실수신, 운영용 서명·스토어 제출은 별도로 남아 있다. 아래 절의 서명 불가·기기 설치 전 상태는 이 후속 검증 이전 기록이다.

## 2026-09-26 최신 개발 상태

- **APNs 갱신:** 사용자가 Firebase에 인증 키를 올렸고, 콘솔에서 개발용 키 ID·팀 ID가 표시되는 것을 확인했다. 프로덕션 키 칸은 비어 있다. 개발 앱의 Apple 팀 설정은 Firebase에 표시된 팀과 맞췄다. 키 파일이나 원문은 프로젝트·보고서에 저장하지 않았다.
- **FCM 등록 경합 수정:** iOS 알림 권한 승인 직후 APNs 토큰이 아직 도착하지 않았으면 FCM 토큰을 요청하지 않고 짧게 재확인한다. 실패 시 앱 복귀 때 다시 시도하며 성공한 경우에만 24시간 갱신 시각을 기록한다. 관련 단위 시험 2개와 정적 분석 통과.
- **기기용 컴파일:** 개발 Bundle ID로 iPhoneOS Debug 빌드를 서명 없이 성공했다. 본인 iPhone 연결도 확인했다. Xcode의 첫 서명 빌드는 기기의 개발자 모드가 꺼져 있어 설치 대상을 사용할 수 없다는 오류로 중단됐다. 이 Mac에는 개발 서명 인증서가 1개 있으나 Firebase APNs 키가 속한 Apple 팀과 다르며, 로컬 프로비저닝 프로파일은 0개다. 팀에 맞는 개발 서명과 기기 등록 전에는 설치·실수신 검증을 완료할 수 없다. 시뮬레이터 빌드와 기기용 컴파일은 Apple 서명·푸시 수신의 증거가 아니다.
- Firebase 프로젝트에 개발용 Apple 앱 `com.gracenote.graceNote.dev`를 등록하고 내려받은 설정을 로컬 `--dart-define-from-file` 빌드 환경에 연결했다. Firebase 식별자와 API 키를 코드에 하드코딩하지 않으며 이 설정 파일은 Git 제외 대상이다. 다른 개발 기기에는 Firebase에서 다시 받은 파일로 동일한 `FIREBASE_IOS_API_KEY`, `FIREBASE_IOS_APP_ID`, `FIREBASE_MESSAGING_SENDER_ID`, `FIREBASE_PROJECT_ID`, `FIREBASE_STORAGE_BUCKET` 값을 빌드 환경에 제공해야 한다.
- Debug 앱은 별도 개발 Bundle ID와 개발 APNs entitlement를 사용한다. Profile/Release는 기존 운영 Bundle ID와 출시 APNs entitlement를 사용한다. Xcode Push Notifications 및 Background Modes, `remote-notification` 모드를 구성했고 최신 iOS 시뮬레이터 Debug 빌드는 성공했다.
- **실제 iOS 푸시는 아직 미검증이다.** 개발 APNs 키는 등록됐지만 운영용 iOS Firebase 앱·설정 및 프로덕션 APNs 키, Apple 서명·실기기 수신 시험은 완료되지 않았다. APNs는 Apple이 앱으로 알림을 전달하는 서비스다. 인증 키 원문을 코드·문서·채팅에 넣지 않는다.
- 아래 2026-09-14 절은 당시 상태를 보존한 기록이며 최신 판정에는 이 절을 우선한다.

## 2026-09-14 시뮬레이터 개발 빌드 검증

- Xcode 26.6과 CocoaPods 1.17을 사용해 `flutter build ios --simulator --debug --no-pub --dart-define-from-file=.local-backups/android-dev-build.json`를 완료했다. `pod install`과 Xcode 빌드가 성공했고, 최종 로그는 `.local-backups/ios-simulator-build-20260914.log`에 있다.
- 산출물은 `build/ios/iphonesimulator/Runner.app`이다. iPhone Simulator용 Debug 앱이며 arm64/x86_64 시뮬레이터 아키텍처를 포함한다. Info.plist의 `plutil -lint` 검사를 통과했고, 표시 이름은 `그루`, Bundle ID는 `com.gracenote.graceNote`, 버전은 `1.9.0+18`, 최소 iOS는 13.0이다. 빌드된 앱 아이콘 카탈로그도 포함된다.
- 빌드에 사용된 환경은 `APP_ENV=development`이며, 설정의 Supabase 주소가 HTTPS `eftdf` 개발 프로젝트를 가리키는 것을 값 노출 없이 확인했다. 산출물의 Dart 커널에서 개발 호스트와 publishable 키가 포함된 것도 확인했다. 입력 설정에는 이 키와 개발 주소만 있고 서비스 권한 키는 없다. 클라이언트 앱에 포함되는 publishable 키는 비밀 키가 아니지만, 현재 앱은 Debug 전용이므로 이 산출물을 운영용으로 배포하지 않는다.
- Debug 앱에는 Flutter Dart VM 서비스의 Bonjour 항목(`_dartVmService._tcp`)과 로컬 네트워크 안내 문구가 포함된다. 이는 이 개발 산출물의 디버깅용 설정이다.
- 빌드 도중 Flutter CLI가 UIScene 수명주기 마이그레이션을 적용했다. `AppDelegate`는 `FlutterImplicitEngineDelegate`에서 플러그인을 등록하고, `Info.plist`는 `FlutterSceneDelegate`를 선언한다. 빌드 로그에 마이그레이션 완료가 기록됐으며 현재 형태는 [Flutter UIScene 마이그레이션 안내](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate)와 일치한다.

### Firebase·APNs 추가 설정 조건

- 현재 `ios/Runner/GoogleService-Info.plist`와 앱 번들의 Firebase plist, APNs entitlement/capability가 없다. 따라서 iOS FCM 푸시는 검증되지 않았다.
- `PushNotificationService.initialize()`는 iOS에서 기본 Firebase 설정으로 초기화를 시도한다. 설정이 없으면 예외를 잡아 앱 시작은 계속하지만, 푸시 서비스는 초기화되지 않아 토큰 발급·등록을 할 수 없다.
- iOS FCM을 확인하려면 실제 Bundle ID `com.gracenote.graceNote`로 등록한 Firebase 앱의 환경별 `GoogleService-Info.plist`, Firebase 프로젝트에 등록한 APNs 인증 키, Xcode의 Push Notifications capability와 유효한 Apple 개발 서명이 필요하다. Firebase는 Apple 앱 등록과 해당 앱의 설정 파일, APNs 인증 키 구성을 안내하고 실기기 준비를 요구한다: [Apple 프로젝트에 Firebase 추가](https://firebase.google.com/docs/ios/setup), [Apple 플랫폼 FCM 설정](https://firebase.google.com/docs/cloud-messaging/ios/get-started).
- 이번 검증은 시뮬레이터 Debug 빌드까지다. 앱 로그인·사진 선택·실기기 동작·푸시 전달, Apple 계정/서명 설정, 배포는 수행하지 않았다. 따라서 iOS 출시나 푸시 완료로 보지 않는다.

아래 2026-09-08 기록은 당시 개발 환경과 검증 상태를 남긴 것이다.

2026-09-08. 코드 설정 보완 단계이며 iOS 빌드·설치 완료가 아니다.

## 반영 사항

- 홈 화면 표시 이름을 `그루`로 변경했다. 기존 Bundle ID와 인증 URL scheme은 보존했다. 개발·운영 앱을 동시에 설치하기 위한 iOS 별도 구성은 아직 필요하다.
- 사용자 키트의 `groo-app-1024.png`를 변경 없이 복사하고 단일 크기 iOS 아이콘으로 연결했다. 1024×1024, 알파 채널 없음, 원본과 SHA256 동일(`b8c7ebfa4f7546ab623494c7c84edb81422dfe1095fe44b62fe53812ebad59fe`). 기존 크기별 파일은 미참조 상태로 보존했다. 2026-09-14 시뮬레이터 빌드에서 `Assets.car`와 `AppIcon` 참조를 확인했다. 실제 기기 홈 화면에서의 표시는 아직 검증하지 않았다.
- Podfile·Xcode 프로젝트·Flutter 프레임워크의 최소 iOS 버전을 13.0으로 맞췄다. 잠금파일의 Flutter `firebase_core` 3.15.2 podspec은 iOS 13.0을 요구하고 네이티브 Firebase/CoreOnly 11.15.0을 사용한다. 기존 12.0 설정은 이 요구와 불일치했다.
- 사진 접근 목적을 프로필 변경·문의 첨부로 명시했다. 현재 앱은 갤러리 사진만 선택하고 카메라·마이크 촬영 기능은 없으므로 촬영 권한은 추가하지 않았다.
- 세 곳의 사진 선택에서 `requestFullMetadata:false`를 사용한다. 이는 선택기의 추가 메타데이터 요청을 줄이는 설정이며 파일 EXIF가 모두 제거됐다는 보장은 아니다.
- 프로필의 사진 선택도 오류 처리 범위에 포함하고 중복 실행을 막았다. 선택 후 화면이 닫혔으면 상태 갱신/업로드를 시작하지 않는다. 문의 사진 선택에도 화면 종료 검사를 추가했다.

## 확인 결과와 제한

Info.plist·AppFrameworkInfo.plist·Xcode 프로젝트 구문 검사와 Podfile Ruby 구문 검사 통과. 사진 화면 정적 검사에는 error가 없으나 경고 3개와 info 34개가 남아 종료 코드 2였다. 이를 전체 정적 검사 통과로 표시하지 않는다. 상세: `evidence/ios-photo-analysis-20260908.log`.

2026-09-08 당시 `xcode-select -p`는 `/Library/Developer/CommandLineTools`였고 CocoaPods 명령도 없었다. 이후 개발 환경 빌드 준비는 위 2026-09-14 항목에 기록했다. 사진 취소/권한 거부/HEIC·로그인 복귀·푸시·탈퇴 검증은 아직 남아 있다. 서버 운영 키로 대신 시험하지 않는다. 실제 계정·서명을 추정하지 않는다.

Android 사진 선택 중 OS가 앱을 종료하는 경우의 `retrieveLostData` 복구는 아직 구현·검증이 필요하다. 개인정보가 담긴 미완성 문의를 다른 계정에 복원하지 않도록 계정/작성 화면 문맥을 포함해 설계해야 한다.

## 공식 근거

- [Apple 단일 크기 앱 아이콘 설정](https://developer.apple.com/documentation/xcode/configuring-your-app-icon): 1024 이미지에서 변형을 생성하는 Xcode 방식.
- [Flutter image_picker 설정](https://pub.dev/packages/image_picker): iOS 사진 접근 문구·추가 메타데이터·실기기 HEIC 시험 및 Android lost-data 복구 안내. 실제 코드 적용은 잠금 버전의 로컬 API도 확인했다.
- [SEED 문서 인덱스](https://seed-design.io/llms.txt)와 seed-docs MCP discover를 확인했다. Flutter용 SEED UI를 새로 설치하지 않고 사용자 키트의 기존 브랜드 자산과 레이아웃 보존 계약을 적용했다.
