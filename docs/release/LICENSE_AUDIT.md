# 라이선스 감사 현황

**2026-09-14 최종 원문 대조:** 현재 잠금파일과 설치 버전 449개가 일치한다. 설치된 패키지 고지 590개와 잠금파일에 고정된 미설치 Linux x64 sharp/libvips 고지 2개를 합쳐 공개 산출물에 592개 기록을 포함했다. 설치 패키지 고지 누락은 0개이며, 현재 macOS에 없는 optional 플랫폼 패키지 69개 중 Linux x64 대상 두 tarball은 공식 npm 원문·무결성·동적 연결 정보를 확인했다. 실제 Vercel 최종 산출물과 대응 소스·재링크 경로는 별도 확인이 남아 있다. [버전·출처·남은 항목](LICENSE_SOURCES.md), [2026-09-14 감사 증거](evidence/admin-license-audit-20260914.json).

초기 점검일: 2026-09-07. 당시 관리자 잠금파일과 Flutter 로컬 패키지의 라이선스 존재 여부를 점검했다. 앱에 직접 포함하는 Pretendard와 SEED Design 고지 원문을 `assets/licenses/`에 보존하고 Flutter 라이선스 화면에서 열람할 수 있게 연결했다. 이 초기 점검은 현재 관리자 의존성 감사와 구분한다. APK·웹 번들에 실제 포함된 전체 패키지와 고지문 대조는 배포 후보 빌드에서 완료한다.

## 관리자 잠금파일

| 라이선스 선언 | 패키지 항목 수 |
| --- | --- |
| MIT | 440 |
| Apache-2.0 | 39 |
| LGPL-3.0-or-later | 10 |
| Apache-2.0 AND LGPL-3.0-or-later AND MIT | 1 |
| Apache-2.0 AND LGPL-3.0-or-later | 3 |
| ISC | 19 |
| Python-2.0 | 1 |
| MPL-2.0 | 13 |
| CC-BY-4.0 | 1 |
| BSD-2-Clause | 8 |
| MPL-2.0 OR Apache-2.0 | 1 |
| BSD-3-Clause | 2 |
| CC0-1.0 | 1 |
| 0BSD | 1 |

플랫폼별 optional 바이너리도 각각 집계하므로 실제 배포 패키지 수와 다르다. 잠금파일 라이선스 선언 누락은 0건이다.

## 추가 검토 대상

- sharp/libvips 관련 항목: LGPL 선언. 플랫폼별 배포 여부와 라이브러리·고지·소스 제공 의무를 산출물 기준으로 확인한다. 해당 선언만으로 앱 전체에 같은 라이선스가 적용된다고 단정하지 않는다.
- lightningcss와 axe-core: MPL 선언. 빌드/개발 도구와 사용자에게 전달되는 코드의 범위를 구분한다.
- DOMPurify: MPL-2.0 또는 Apache-2.0 선택 라이선스 선언. 원문 고지를 보존한다.
- caniuse-lite: CC-BY-4.0 선언. 배포 포함 여부와 출처 고지를 확인한다.
- SEED 키트: 에셋/토큰 적용 시 LICENSE·NOTICE를 함께 보존한다. 당근 상표·로고를 사용하지 않는다.
- Pretendard와 이미지·로고: 패키지 목록만으로 권리 확인이 끝나지 않는다. 원본 라이선스를 별도 점검한다.

## Flutter

210개 로컬 패키지 설정을 확인했다. Flutter SDK 하위 패키지는 상위 SDK LICENSE도 확인했다. 자체 프로젝트 grace_note 이외의 패키지에서 LICENSE 파일을 찾았다. 자체 서비스의 배포 라이선스는 별도 결정 사항이다. 파일 존재와 해시 기록은 모든 의무의 법적 해석이나 앱 내 고지 구현 완료를 뜻하지 않는다.

### 홈 위젯 의존성 — 2026-09-25

`home_widget` 0.10.0을 Flutter 의존성으로 추가하고 `pubspec.lock`에 버전을 고정했다. 패키지 원문의 BSD-3-Clause 고지를 `assets/licenses/home_widget/LICENSE`에 보존했다. 이 파일은 앱의 기존 `assets/licenses/` 라이선스 열람 경로에 포함되며, Android 위젯 provider와 iOS WidgetKit 확장은 프로젝트 코드다. 최종 Android·iOS 배포 후보에서 실제 번들 고지 경로와 패키지 버전을 다시 대조한다.

## 완료 조건

1. 실제 Android APK·관리자/앱 웹 산출물에 포함되는 패키지·폰트·이미지를 확정한다.
2. 해당 버전의 LICENSE·NOTICE와 배포 의무를 검토하고 사용자 열람 경로를 구현한다.
3. 배포 소스와 원본/수정 자산 출처를 기록한다.
4. 미확인 항목을 숨기지 않고 배포 전 체크에 남긴다.

[전체 수집 목록](evidence/license-inventory.json)

## 관리자 고지 수집·열람 경로 — 2026-09-08

`python3 scripts/collect-admin-licenses.py`가 설치된 패키지와 잠금파일 버전을 대조하고 LICENSE/NOTICE/COPYING/COPYRIGHT 및 Next 내부 번들 고지를 수집한다. 버전 불일치나 패키지 밖을 가리키는 파일은 실패한다. 패키지에 없는 라이선스 원문을 SPDX 이름만으로 합성하지 않는다.

472개 설치 패키지에서 별도 파일 575개와 검토된 README 내 전체 라이선스 2개를 수집했다. Pretendard·SEED 원문도 함께 포함한다. 결과는 `admin-web/public/third-party-notices.txt`, 패키지/파일별 해시는 `evidence/admin-license-notices.json`이다. 설치하지 않은 플랫폼 항목 68개와 고지 원문 미확인 패키지 20개는 별도 목록에 남겼다. macOS에서 수집한 바이너리 목록이 Linux/Vercel 배포물 전체를 대표하지 않으므로 실제 출시 후보 설치 환경에서 재수집·대조해야 한다.

`/legal/licenses`에서 고지 원문을 열 수 있으며 기존 정책 문서 메뉴에 연결했다. 로컬 HTTP 200 및 원문 해시 일치, 관리자 타입 검사 통과. 증거: `evidence/admin-license-http-20260908.json`, `evidence/admin-license-types-20260908.log`. 서버 응답 확인이며 전체 브라우저 시각 검수는 아니다.

특히 sharp-libvips는 패키지 README에 LGPL 구성 라이브러리 목록이 있으나 전체 고지 원문·해당 버전 소스·재배포 조건 검토가 남아 있다. Next/Supabase 모노레포 소속 패키지의 상위 라이선스 적용 근거와 일부 소형 패키지의 원문도 보완해야 한다. 모든 라이선스 의무를 이 파일 한 개로 충족했다고 표시하지 않는다.

수집물을 갱신하는 시점은 의존성 설치/잠금파일 변경 후 및 최종 배포 후보 빌드 전이다. 네트워크나 원격 저장소를 자동 조회하지 않는다. 생성된 고지가 오래된 채로 배포되지 않도록 최종 R20에서 잠금파일 해시와 수집 해시를 대조한다.

공식 참고: [Apache 2.0 원문](https://www.apache.org/licenses/LICENSE-2.0)의 배포 고지 조건, [sharp 설치 문서](https://sharp.pixelplumbing.com/install/)의 플랫폼별 바이너리 범위. 개별 라이선스 원문·버전 대조를 대신하지 않는다.

## SheetJS 공식 수정 버전과 고지 재생성 — 2026-09-08

xlsx를 0.18.5에서 공식 CDN 0.20.3으로 교체하고 잠금파일의 무결성 해시를 보존했다. Apache-2.0 원문을 수집기에 다시 반영했다. 현재 설치 패키지는 464개, 별도 고지 파일 567개 및 README 원문 2개다. 원문 미확인 20개는 그대로 남아 있다. 취약점 진단과 남은 처리 순서는 `DEPENDENCY_REMEDIATION.md`를 따른다.

## 보안 의존성 갱신 후 고지 — 2026-09-08

Next.js 16.3.4 및 호환 의존성 갱신 후 수집기를 다시 실행했다. 현재 설치 패키지 449개, 별도 고지 569개와 README 전체 라이선스 2개다. 원문 미확인 항목은 21개이며 이전 20개 목록을 최신으로 오해하지 않는다. 전체 목록은 `evidence/admin-license-notices.json`. npm 취약점 진단 0개와 라이선스 의무 검토 완료는 서로 다른 판정이다.

## 후속 원문 보완 — 2026-09-08

`natural-compare@1.4.0`은 정확한 배포 커밋 README의 저작권 표기와 저자가 연결한 MIT 전문을 함께 보존했다. `@humanfs/types@0.15.0`은 정확한 커밋의 패키지 README가 선언한 Apache 2.0과 Apache 공식 전문을 보존했다. 패키지 버전을 최신 소스 라이선스로 대체하거나 저작권 연도를 추정하지 않았다.

현재 설치 449개 패키지, 원문 고지 582개, 미확인 패키지 8개다. 로컬 관리자 웹의 고지 응답은 생성 파일과 SHA-256이 일치했다. [HTTP 검증](evidence/admin-license-http-latest-20260908.json). 이전 580개/10개 결과는 당시 이력이다.

sharp의 정확한 배포 커밋에서 제3자 고지 목록을 확보했고 설치된 macOS 바이너리의 라이브러리 버전 28개를 추출했다. 저장소 자체 Apache 라이선스를 libvips 바이너리의 LGPL 고지로 잘못 대체하지 않았다. 라이브러리별 전문·재배포 의무와 실제 출시 플랫폼은 계속 검토 중이다. [네이티브 목록](evidence/sharp-native-dependencies-20260908.json). README에 MIT 한 줄만 있는 다른 패키지는 완전한 원문 확보로 계산하지 않았다.

## 관리자 설치 패키지 잔여 원문·배포 의무 최종 감사 — 2026-09-14

`admin-web/package-lock.json` SHA-256 `a496b3c1d8d2c00dfd1c96d86455e2b99e98b8727b072c0c10c9a9308e185128`을 기준으로 현재 설치된 449개 패키지 버전과 잠금파일을 직접 대조했다. 패키지 manifest, 설치 파일과 README, 기록된 경우 정확한 소스 커밋 및 npm tarball 무결성 값을 검토했다. 이전 수집에서 고지 파일이 없었던 8개 항목은 다음과 같이 보완해 공개 고지 산출물에 넣었다.

| 패키지 | 선언 라이선스 | 현재 대조 결과 |
| --- | --- | --- |
| `@img/sharp-libvips-darwin-arm64@1.3.3` | LGPL-3.0-or-later | 정확한 버전의 제3자 구성요소 목록과 원문 출처를 보존했다. 개별 구성요소의 전체 원문 및 실제 출시 바이너리 의무는 미판정이다. |
| `@tybys/wasm-util@0.10.1` | MIT | 정확한 버전의 README·manifest와 잠금파일 무결성을 대조하고 MIT 고지를 보완했다. |
| `@types/json5@0.0.29` | MIT | 잠금파일 무결성, manifest, README와 정의 파일의 저작자 표기를 대조했다. |
| `client-only@0.0.1` | MIT | 잠금파일 무결성과 manifest를 대조했다. tarball에 저작권 표기가 없어 React 출처를 근거로 한 저작자 표기는 추론임을 고지에 명시했다. |
| `keyv@4.5.4` | MIT | 잠금파일 무결성, manifest와 README의 저작자 표기를 대조했다. |
| `language-subtag-registry@0.3.23` | CC0-1.0 | 정확한 버전의 README 및 CC0 법률문서 출처를 대조했다. |
| `language-tags@1.0.9` | MIT | 정확한 버전의 README, 저작권 표기와 잠금파일 무결성을 대조했다. |
| `stable-hash@0.0.5` | MIT | 정확한 버전의 README 및 소스 커밋을 대조했다. 원문에 연도가 없어 임의로 추가하지 않았다. |

`python3 scripts/collect-admin-licenses.py` 실행 결과는 설치 패키지 449개, 설치 파일 고지 567개, README 라이선스 절 2개, 설치된 패키지용 보완 고지 21개다. 여기에 잠금파일에만 있는 Linux x64 대상 optional 패키지 보완 고지 2개를 추가해 공개 파일에는 총 592개 기록이 들어간다. 설치 패키지 고지 누락은 0개다. 생성 파일은 `admin-web/public/third-party-notices.txt`이며, 상세 해시와 패키지 매핑은 [수집 결과](evidence/admin-license-notices.json), [재생성 검증](evidence/admin-license-supplements-verification-20260914.json)에 기록했다.

이 결과는 최종 배포 대상의 모든 라이선스 의무가 완료됐다는 뜻이 아니다. 이 감사 환경은 macOS이며 optional 플랫폼 패키지 69개가 설치되지 않았다. Linux x64 후보 tarball 두 개는 공식 npm 원문에서 직접 확인했지만, Vercel의 실제 최종 산출물을 만들거나 검사한 것은 아니다. libvips 대응 소스 제공 방식과 최종 운영 환경에서 사용자 또는 수령자가 라이브러리를 교체·재링크할 수 있는 경로를 확정해야 한다. [플랫폼 및 의무 대조 기록](evidence/admin-license-audit-20260914.json).

## Linux/Vercel sharp 패키지와 standalone 고지 — 2026-09-14

잠금파일에 고정된 Linux glibc x64 후보 `@img/sharp-linux-x64@0.35.4`와 `@img/sharp-libvips-linux-x64@1.3.3`을 공식 npm 레지스트리에서 `npm pack --ignore-scripts`로 임시 폴더에 받았다. 계산한 두 tarball SHA-512 값이 `package-lock.json` 무결성과 일치했다. 원문·파일 목록·해시·버전은 [Linux sharp 감사 증거](evidence/admin-linux-sharp-audit-20260914.json)에 기록했다.

`@img/sharp-linux-x64` tarball에는 Apache-2.0 `LICENSE`와 README가 있고 별도 `NOTICE`는 없다. 전체 LICENSE·README를 보완 고지로 추가했다. `@img/sharp-libvips-linux-x64` manifest는 `LGPL-3.0-or-later`를 선언하지만 tarball에는 LICENSE/NOTICE가 없다. tarball README의 28개 구성요소별 라이선스 목록과 `versions.json`을 고지에 보존했고, 보수적으로 공식 GNU LGPLv3 및 GPLv3 전문도 함께 넣었다.

Linux ELF 동적 연결 기록은 `sharp-linux-x64-0.35.4.node`가 `libvips-cpp.so.8.18.6`을 필요로 하고 상대 RPATH를 사용하며, libvips 공유 객체가 `$ORIGIN` RUNPATH와 glibc/C++ 시스템 런타임에 연결됨을 보인다. 28개 구성요소는 별도 DT_NEEDED 공유 라이브러리로 나타나지 않는다. 이 사실만으로 구성요소의 정적 포함 방식이나 법적 결론을 단정하지 않으므로 고지·소스 의무를 보수적으로 적용한다.

LGPLv3 제4절에 따라 배포 사본마다 해당 라이브러리와 라이선스를 명확히 알리고 GPL·LGPL 전문을 제공한다. 사용자가 받은 결합물을 수정·역분석해 LGPL 라이브러리 변경을 디버깅할 수 있어야 하며, 제4(d)항의 두 경로 중 대응 소스와 재결합 가능한 응용 코드 제공 또는 수정된 인터페이스 호환 공유 라이브러리를 사용할 수 있는 적합한 동적 연결 메커니즘을 확인해야 한다. 실제 Vercel 산출물·수령자·교체 가능성은 이 로컬 감사로 확인되지 않았으므로 출시 전에 해당 경로를 증명하거나 필요한 대응 소스/재링크 자료를 배포물과 함께 제공한다. 원문은 [GNU LGPLv3](https://www.gnu.org/licenses/lgpl-3.0.txt) 및 [GNU GPLv3](https://www.gnu.org/licenses/gpl-3.0.txt)다.

관리자 `/legal/licenses`는 `/third-party-notices.txt`를 연다. Next standalone 산출물은 `public`과 `.next/static`을 기본 복사하지 않으므로 `admin-web/scripts/package-standalone-notices.mjs`가 두 경로를 복사하고 공개 고지 해시를 확인한다. `build:standalone`은 glibc 2.28 이상 Linux x64 호스트만 허용하고, output tracing에 `sharp`와 플랫폼별 `@img/sharp-*` 파일을 포함한다. 실행 순서와 실제 Vercel 빌드에서 남는 검증은 [standalone 배포 고지 안내](ADMIN_STANDALONE_LICENSES.md)에 기록했다. Next 공식 standalone 지침도 `public`/static 파일을 직접 복사하도록 안내하며, [Vercel Build Output API](https://vercel.com/docs/build-output-api)는 native binary 프로젝트의 Linux x64 빌드를 권장한다.
