# Flutter UI 일관성 점검 — 2026-09-22

출석 조장 공간과 관리자 공간의 출석 흐름에서 모달·팝업이 서로 다른 기본 Material 표면을 사용하던 문제를 점검하고, 기존 동작을 유지한 채 공통 스타일을 적용했다. SEED Design의 Dialog 기준(제목·본문·푸터 구조와 경고 목적의 Alert Dialog 분리)과 상호작용 지침(최소 터치 영역, 과한 테두리 대신 표면 대비)을 Flutter의 `ShadDialog`/Material API에 맞춰 매핑했다.

## Before / After

| Before | After |
| --- | --- |
| `AlertDialog`가 각 화면의 기본 Material 색상·모서리·배리어를 사용 | [`AppAlertDialog`](../../lib/core/widgets/app_dialog.dart)와 `ThemeData.dialogTheme`로 흰색 표면, 20px 곡률, cool gray 테두리, 공통 배리어를 사용 |
| `showDialog` 안에 `ShadDialog`를 직접 넣어 Shad 전환·배리어가 적용되지 않음 | `showAppShadDialog`로 전환해 Shad의 모달 전환과 Material과 같은 공통 배리어·`ShadDialogTheme`를 적용 |
| 출석 주차 선택·검색 날짜·그룹 편집 날짜·기도 목록 주차 선택이 각자 `Center`/`Material`/그림자 컨테이너를 생성 | [`AppDialogSurface`](../../lib/core/widgets/app_dialog.dart)로 같은 표면·테두리·최대 너비를 공유 |
| 메모 붙여넣기, 합조 선택, 새가족 모임 없음 확인이 기본 `AlertDialog` | 공통 `AppAlertDialog`로 전환하고 기존 결과 반환·취소 흐름 유지 |
| 조장 출석 통계의 등록 CTA가 `neutralSolid`, 관리자 출석 명단의 참석 표면이 `accentViolet` | 등록 CTA는 `actionPrimary`(`#D2470D`), 참석 표면은 `completionSurface`와 `chartAccent`(teal)로 의미를 맞춤 |
| 바텀시트·팝업 메뉴·날짜/시간 선택기가 플랫폼 기본 표면과 색상을 따름 | `bottomSheetTheme`, `popupMenuTheme`, `datePickerTheme`, `timePickerTheme`에 공통 표면·곡률·액션 색상을 적용 |
| `primaryViolet` 레거시 이름이 실제 CTA에서 어두운 neutral 값을 가리킴 | 레거시 호출 호환성은 유지하되 값은 `actionPrimary`로 매핑하고 신규 공통 코드에는 semantic 색상 이름 사용 |

## 점검 범위

초기 조사에서 Flutter `lib` 전체의 `AlertDialog`, 직접 `Dialog`, `showDialog`, `showModalBottomSheet`, `showGeneralDialog`, `PopupMenuButton`, `DropdownButton`, `showDatePicker`, `showTimePicker`, Shad 모달 사용처를 검색했다. 다음 주요 화면을 실제 수정했다.

- 출석: `attendance_check_screen.dart`, `attendance_prayer_screen.dart`, `attendance_dashboard_screen.dart`, `department_attendance_dashboard_screen.dart`, `memo_paste_dialog.dart`
- 주차·검색·그룹 편집: `prayer_list_screen.dart`, `search_screen.dart`, `member_edit_screen.dart`
- 인증·프로필·관리: `church_selection_screen.dart`, `profile_setup_screen.dart`, `login_screen.dart`, `phone_verification_screen.dart`, `admin_member_detail_screen.dart`, `department_member_directory_screen.dart`
- 기타 확인·삭제: `group_leader_admin_screen.dart`, `personal_devotion_screen.dart`, `more_screen.dart`, `profile_screen.dart`, `inquiry_screen.dart`

## 잔여 예외

- `inquiry_screen.dart`의 `showGeneralDialog` 두 곳은 첨부 이미지 전체 화면 확대 전용이다. 검은 배리어와 `InteractiveViewer`가 콘텐츠의 일부이므로 일반 확인 다이얼로그 표면으로 합치지 않았다.
- 바텀시트 호출은 입력 폼·기도 카드·공간 선택처럼 화면 하단 전환이 의미에 맞는 흐름이다. 전역 `bottomSheetTheme`와 기존 완료 대기 래퍼를 적용했으며, 입력 폼 안쪽의 키보드 대응 패딩·드래그 핸들은 각 콘텐츠의 요구 때문에 유지했다.
- `showDatePicker`와 `showTimePicker`는 Flutter 접근성·로케일·키보드 동작을 유지해야 하므로 래퍼로 교체하지 않고 전역 테마로 색상과 곡률만 맞췄다.
- `PopupMenuButton`과 `DropdownButton`은 선택 메뉴 역할이므로 Shad Dialog로 바꾸지 않았다. 전역 `popupMenuTheme`와 입력 테마가 적용되며, 날짜·출석 상태 등 현재 화면의 선택 의미는 유지된다.

## 검증

- `flutter analyze --no-pub` 실행: 새 오류 없음. 저장소 기존 lint/info 항목은 남아 있다.
- `test/features/attendance/memo_paste_dialog_test.dart`에 공통 `AppAlertDialog` 렌더링 검증을 추가했고, 메모 분석 실패·선택 적용·취소·비동기 응답 지연 시 기존 동작 테스트를 유지했다.
- `dart format`으로 수정한 Dart 파일을 포맷했다.

참고한 SEED 문서: [Dialog](https://seed-design.io/react/components/dialog), [Alert Dialog](https://seed-design.io/react/components/alert-dialog), [Interaction States](https://seed-design.io/react/components/concepts/interaction-states), [Scale Feedback](https://seed-design.io/react/components/concepts/scale-feedback).

## 관리자 웹 대화상자 점검

관리자 웹의 native `alert`, `confirm`, `prompt` 호출 124건(16개 파일)을 전수 확인하고 공통 Promise 서비스로 교체했다. 호출부의 확인·취소·입력 반환 흐름은 유지하면서, 앱 레이아웃에 하나의 `DialogProvider`를 연결해 같은 native `<dialog>` 표면을 사용한다.

| Before | After |
| --- | --- |
| 브라우저 기본 `alert/confirm/prompt`가 페이지별로 서로 다른 창과 색상으로 노출 | [`DialogProvider`](../../admin-web/src/components/DialogProvider.tsx)의 `dialog.alert/confirm/prompt`가 제목·본문·푸터·브랜드 CTA를 공유 |
| `confirm`이 즉시 반환되어 삭제·비활성화·시즌 적용 흐름과 서비스 모달이 섞임 | `await dialog.confirm(...)`으로 확인 후에만 변경을 실행하고 취소는 기존 `return` 경로로 종료 |
| `prompt`가 브라우저 입력창으로 열리고 취소·기본값 반환이 화면별로 다름 | `await dialog.prompt(...)`가 기본값·필수 입력·`null` 취소를 동일하게 반환 |
| 기존 [`Modal`](../../admin-web/src/components/Modal.tsx)이 div 오버레이에 의존해 Escape·포커스·dialog 이름 연결이 약함 | native `<dialog>.showModal()`과 `cancel` 이벤트, `aria-labelledby`/`aria-describedby`, 기본 포커스 이동을 적용 |
| 비밀번호 재설정, 칸반 조 설정·생성, 설문 응답 상세가 화면별 오버레이·drawer로 구현됨 | 공통 [`Modal`](../../admin-web/src/components/Modal.tsx)로 표면·Escape·배리어·닫기 버튼을 통일하고 기존 입력·취소 흐름을 유지 |
| 교회 이동 폼이 별도 native `<dialog>`의 닫기 동작을 직접 관리함 | 공통 `Modal`을 사용하되 이동 중에는 헤더·Escape·취소로 닫히지 않도록 busy 가드를 유지 |

### 점검 범위와 잔여 예외

- 출석, 조편성, 성도 목록·상세, 복구, 부서·교회, 공지, 문의, 관리자 요청, 인앱 메시지, 일괄 업로드, 칸반 조 메뉴의 호출을 모두 공통 서비스로 연결했다.
- `admin-web/src`에서 호출부 기준 `alert(`·`confirm(`·`prompt(` 잔여 검색 결과는 0건이다. 공통 서비스의 API 선언 3개는 의도된 공개 인터페이스다.
- `PersonChurchTransferDialog`는 교회 이동 전용 입력 폼이므로 공통 `Modal` 안에 전용 필드·확인 체크·busy 중 닫기 차단을 유지했다. 이동 중 오류·성공 반환과 취소 흐름은 기존과 같다.
- 로그인 비밀번호 재설정, 칸반의 조 설정·신규 조 생성, 인앱 메시지 설문 응답 상세는 공통 `Modal`로 전환했다. 응답 상세는 데이터 확인 역할을 유지하면서 drawer 대신 동일한 접근성 표면을 사용한다.
- 문의 첨부 이미지 전체 화면 확대, 전용 `Sidebar`, `Tooltip`, 칸반 기간 편집 `PeriodEditPopover`는 각각 확대·탐색·보조 설명·anchored 편집 역할이므로 잔여 전문 표면으로 유지한다.
- 삭제·비활성화·종료처럼 되돌리기 비용이 큰 확인은 destructive 색상으로 구분했다. 중복 확인·시즌 불러오기 등 정보성 확인은 브랜드 action 색상을 사용했다.

### 관리자 웹 검증

- `npx tsc --noEmit`: 통과.
- 고정 호출 검색: native `alert/confirm/prompt` 호출부 0건.
- `git diff --check`: 통과.

## 통합 검수 보완

- 사용자 최종 선호에 따라 조장·관리자 출석 요약은 `chartAccent → brandPressed` 그라데이션으로 통일한다. 상태별 서로 다른 주황·갈색 표면을 추가하지 않는다. 공통 `AttendanceSummarySurface`를 사용하며 역할별 데이터·업무 범위는 유지한다.
- 공통 창의 닫힘 전환이 끝난 다음 후속 화면을 열도록 했다. 메모 취소·늦은 분석 응답을 포함한 6개 Flutter 시험 통과.
- 관리자 공통 확인창을 실제 브라우저에서 검사했다. 취소 후 가상 변경 0건, 확인 후 1건, 입력 반환, 중첩 Escape 시 최상단 창만 닫힘, 호출 버튼 초점 복귀를 확인했다. 긴 본문은 제목·버튼을 고정하고 본문만 스크롤한다.
- 관리자 웹은 번들된 Pretendard를 그대로 쓰며 불필요한 Google 글꼴 다운로드를 제거해 빌드의 외부 통신 의존성을 줄였다. 출시 빌드와 CSS 확인 6항목, 업무 로직 179개 시험 통과.
- 사진 전체화면 확대, 탐색 사이드바, 툴팁은 목적이 다른 표면으로 유지한다. 소스 전수조사와 공통 컴포넌트 검증이며, 모든 화면의 모든 기기 조합을 확인했다는 뜻은 아니다.

## 기도소식의 공간별 조 목록 불일치

시즌 적용 후 추가된 조는 `groups`에는 있지만 해당 시즌의 편성표에 연결되지 않을 수 있었다. 나의 공간은 실제 소속을 읽어 표시하지만 조장·관리자 기도소식은 편성표 우선 목록이라 누락됐다.

- 시즌에 연결되지 않은 실제 조는 선택 주차의 활성 기간을 확인한 뒤 보강한다.
- 기존 기도 기록으로 이미 포함된 조를 다시 넣지 않는다.
- 시작 전 조·종료된 조·시즌에서 제외된 조를 무조건 되살리지 않는다.
- 활성 추가 조 표시, 기존 기록이 있는 조의 중복 방지, 시작 전 제외, 시즌 종료 우선 적용을 가상 repository 시험으로 검증했다.

DEV 조회는 조/시즌 연결의 집계만 확인했으며 기도 원문은 조회하지 않았다.

## Android 실기기 확인 결과

- 기도소식/공통 출석 요약 변경을 포함한 개발 앱을 설치하고 조장·관리자 공간에서 출석 화면 진입과 공간 전환을 확인했다.
- 9월 3주차 기도소식에서 두 역할 모두 ‘개발 조장 연습조’가 조별 목록에 표시되는 것을 확인했다. 기록 저장·삭제는 하지 않았다.
- 기록 제목에서 조 이름 전체의 ‘조’를 제거하던 처리를 끝 글자에만 적용하도록 추가 수정했다. 새 APK 빌드는 성공했으나 설치 중 USB 연결이 끊겨 이 표시 수정본의 설치는 대기 중이다.
- 메모 취소·늦은 응답 처리는 자동 시험으로 확인했으며 이번 마지막 실기기 취소 흐름은 재확인하지 않았다.

## 추가 요청: 루디 프로필과 합조 선택

| Before | After |
| --- | --- |
| 사진 없는 프로필에 이름 글자·사람 아이콘이 화면마다 다름 | 공통 `GrooAvatar`로 루디 표시. 실제 사진 우선, 로딩·오류 때도 루디 사용 |
| 합조 목록마다 같은 설명 반복, 항목을 누르면 바로 합조 시작 | 제목 아래 안내 한 번, 조 이름 라디오 선택 후 확인. 선택 전 확인 비활성, 취소 시 무변경 |
| 다중소속 상세의 조회 대상 소속이 모호함 | 선택한 부서·조로 관리 정보 조회, 기도 이력은 사람 기준 조회 |

참고한 공식 문서: [SEED Dialog](https://seed-design.io/react/components/dialog), [Radio Group](https://seed-design.io/react/components/radio-group). Flutter에서는 기존 공통 모달과 네이티브 단일 선택 위젯으로 구현했다.
