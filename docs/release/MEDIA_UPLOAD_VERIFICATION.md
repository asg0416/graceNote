# 사진 선택·전송 검증

2026-09-08. 기존 문의 작성에서 사진 업로드 오류를 숨기고 성공한 사진만 반환해, 누락된 첨부가 있는 문의도 접수 완료로 표시될 수 있었다. 앱의 문의 작성·답변은 공통 업로드 함수를 사용해 실패를 화면까지 전달하도록 수정했다. 성공 전 초안을 비우지 않는다.

## 반영한 동작

- 사진 선택·전송 중 반복 실행을 막고, 전송할 사진과 글을 시작 시 고정한다. 전송 중 글·종류·첨부 변경을 막는다.
- 문의 초안은 해당 화면을 연 계정에 묶는다. 사진 선택·읽기·업로드 후 계정 또는 화면이 바뀌면 후속 저장을 중단한다.
- 프로필 사진도 선택·파일 읽기·업로드 전후에 원래 계정과 화면을 확인한다.
- 문의 답변 완료 후 화면이 닫혔거나 계정이 바뀌면 이미 해제된 입력창을 수정하지 않는다.
- 이름이 없는 이미지도 MIME 정보가 있으면 올바른 파일 확장자를 사용한다. 기존 화면 배치와 정상 전송 흐름은 유지한다.

## 증거와 한계

모의 Storage 응답을 사용한 사진 일부 실패·계정 변경 전/도중·목록 고정 네 시험을 포함해 Flutter 전체 54개 시험 통과. 첫 시험에서 이름 없는 PNG의 jpg 확장자 문제가 발견돼 MIME 확장자 처리 후 통과했다. 최종 정적 분석은 오류 0개·기존 경고 3개·정보 32개로 종료 코드 2이며, 경고 없는 상태라고 판정하지 않는다.

- `evidence/media-upload-tests-20260908.log`: 최초 집중 시험과 확장자 실패 기록.
- `evidence/media-upload-flutter-full-20260908.log`: 수정 후 전체 54개 통과.
- `evidence/media-upload-analyze-final-20260908.log`: 최종 정적 분석.
- `evidence/android-media-build-20260908.log`, `evidence/android-media-artifact-20260908.json`: 수정 반영 APK 빌드·패키징 통과.

실제 Storage 전송·휴대폰 갤러리·앱 강제 종료 복구는 미검증이다. Storage와 문의 DB 저장은 하나의 트랜잭션이 아니므로 실패 파일 수명 관리가 필요하다. 계정 변경 확인은 클라이언트 보호이며 서버 RLS를 대체하지 않는다. Android 프로세스 종료 시 `retrieveLostData` 복구는 아직 구현하지 않았다.

## 문의 첨부 일부 실패 정리 — 2026-09-08

같은 계정·화면에서 첨부 일괄 업로드가 실패하면 이번 작업에서 성공 응답이 확인된 임시 파일만 Storage API로 정리한다. 문의 저장에 반환하기 전이므로 기존 문의 파일은 삭제하지 않는다. 계정/화면이 바뀌면 이전 계정 파일 삭제를 시도하지 않는다. 정리도 실패하면 원래 업로드 오류를 보존하고 초안을 성공 처리하지 않는다.

실패 재현 후 집중 시험 5개 및 Flutter 전체 59개 통과, 변경 파일 정적 검사 문제 0개. [전체 시험](evidence/inquiry-partial-cleanup-flutter-full-20260908.log). 업로드 응답 유실로 성공 여부가 불명확한 파일, 계정 변경, DB 저장 응답 실패, 앱 강제 종료·CDN 캐시는 이 클라이언트 정리만으로 해결되지 않는다.

## 실제 DEV Storage 검증

실제 Flutter 함수의 첫 시험은 실패했다. 기존 Storage 정책에 DELETE 권한이 없어 삭제 요청이 성공 응답을 받아도 파일이 남았다. `inquiry_image_owner_cleanup.sql`은 인증된 업로더의 owner_id와 자신의 폴더가 모두 일치하는 파일만 삭제하도록 한다. 관리자 답변이 같은 문의자 폴더에 있어도 문의자가 삭제할 수 없다. 기존 등록/조회 정책을 바꾸지 않았다.

격리 SQL 시험에서 본인 파일만 삭제되고 다른 업로더·다른 폴더 파일이 유지됐다. 이 시험은 실제 파일이 없는 로컬 합성 메타데이터를 롤백하며 Storage의 직접 삭제 보호 플래그는 이 로컬 시험 트랜잭션에만 설정한다. 실제 DEV 파일은 전부 Storage API로 처리했다.

DEV 정책 적용 후 실제 Flutter 함수 재시험 통과: 첫 사진 업로드 성공, 두 번째 사진 읽기 실패, 이번 배치 파일 정리, 기존 sentinel 파일 보존. 실제 API로 같은 폴더의 다른 업로더 파일 삭제가 거절되는 것도 확인했다. 합성 파일 잔여 0개, 합성 Auth 계정 삭제 완료. [최종 API 결과](evidence/inquiry-storage-api-summary-20260908.json), [Flutter 실제 시험](evidence/inquiry-storage-api-final-20260908.log), [로컬 정책 경계](evidence/inquiry-owner-policy-final-20260908.log).

Storage 후보는 person 42단계와 별도다. `storage.objects` 소유 권한으로 적용해야 하며 일반 로컬 postgres 역할은 소유자가 아니어서 적용을 거절하는 것을 확인했다. 객체 소유권을 바꾸거나 기존 RLS를 끄지 않았다. DEV 보안 진단은 INFO 5 / ERROR 2 / WARN 157이다.

최신 Android debug·Flutter 웹 release 빌드와 개발 서버/정책/고지 포함 검사는 통과했다: [Android](evidence/android-inquiry-cleanup-artifact-20260908.json), [웹](evidence/web-inquiry-cleanup-artifact-20260908.json). 실제 휴대폰 갤러리와 프로세스 종료 복구는 남아 있다.
