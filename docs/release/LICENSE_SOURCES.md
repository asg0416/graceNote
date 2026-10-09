# 라이선스 원문 보완 출처

현재 기준일: 2026-09-14. npm 잠금파일과 설치된 패키지 버전을 대조하고, 이전에 누락된 8개 설치 패키지의 원문·버전 근거 및 고지를 보완했다. 아래 2026-09-08 집계와 잔여 목록은 당시 기록이며, 최신 결과는 첫 번째 절과 [2026-09-14 감사 증거](evidence/admin-license-audit-20260914.json)를 따른다. 실행 코드를 내려받거나 패키지 버전을 변경하지 않았다. `supplemental-notices.json`은 패키지 이름·정확한 버전·출처 URL·커밋·파일 해시를 기록한다. 수집기는 파일 해시를 검증하며 버전이 바뀌면 옛 보완 고지를 적용하지 않는다.

## 2026-09-14 잔여 8개 패키지 원문·고지 보완

다음 8개는 이전 관리자 고지 산출물에서 파일 고지가 누락됐던 항목이다. 설치 경로의 manifest 및 잠금파일 버전·무결성을 대조하고, 가능한 항목은 정확한 upstream 소스 버전의 README와 파일 트리까지 확인했다. MIT·CC0 원문 보완 자료는 `licenses/upstream/`에 보존했으며 수집기에 등록해 생성된 관리자 고지에 포함했다.

| 패키지 | 라이선스 | 대조한 근거와 범위 |
| --- | --- | --- |
| `@img/sharp-libvips-darwin-arm64@1.3.3` | LGPL-3.0-or-later | 정확한 upstream 커밋의 README와 제3자 구성요소 목록. 각 구성요소의 전체 원문과 최종 배포 의무는 미판정이다. |
| `@tybys/wasm-util@0.10.1` | MIT | 정확한 버전의 README SHA-256·manifest, tarball 무결성 및 저작자 표기. 배포본에 LICENSE 파일이 없어 MIT 원문을 명시적으로 보완했다. |
| `@types/json5@0.0.29` | MIT | tarball 무결성, manifest, README와 TypeScript 정의의 저작자 표기. |
| `client-only@0.0.1` | MIT | tarball 무결성과 manifest. 배포 파일에 저작권 줄이 없어 React 프로젝트를 바탕으로 한 저작자 표기가 추론임을 고지에 표시했다. |
| `keyv@4.5.4` | MIT | tarball 무결성, manifest와 README의 저작자 표기. |
| `language-subtag-registry@0.3.23` | CC0-1.0 | 정확한 버전의 README SHA-256, manifest 선언 및 CC0 공식 법률문서 링크. |
| `language-tags@1.0.9` | MIT | 정확한 버전의 README SHA-256, 저작권 표기와 manifest 선언. |
| `stable-hash@0.0.5` | MIT | 정확한 버전의 README SHA-256, source commit 및 manifest 선언. 원문에 연도가 없어 추가하지 않았다. |

수집 후 설치 패키지 449개, 설치 패키지 고지 590개, 잠금파일 전용 Linux x64 optional 패키지 고지 2개로 공개 산출물 기록은 592개다. 설치 패키지 고지 누락은 0개다. 현재 macOS에 설치되지 않은 optional 플랫폼 패키지는 69개이며, Linux x64 후보 두 패키지의 원문은 별도 공식 npm tarball로 대조했다. [재생성 검증과 잔여 판정 범위](evidence/admin-license-supplements-verification-20260914.json).

## 2026-09-14 Linux x64 sharp/libvips tarball 대조

잠금파일의 Linux glibc x64 후보 두 개를 공식 npm 레지스트리에서 `npm pack --ignore-scripts`로 받아 임시 폴더에서 검사했다. 두 tarball의 계산 SHA-512 무결성이 package-lock 값과 일치했다. 감사 환경은 macOS라 설치되지 않았지만, generator가 lockfile 버전과 정확히 일치하는 보완 등록 항목을 공개 고지에 포함한다.

| 패키지 | 고정 버전·라이선스 | tarball 원문 및 판정 |
| --- | --- | --- |
| [`@img/sharp-linux-x64`](https://registry.npmjs.org/%40img%2Fsharp-linux-x64/0.35.4) | 0.35.4 · Apache-2.0 | `package.json`, `LICENSE`, README 포함, 별도 `NOTICE` 없음. tarball 원문 세 파일을 [보완 고지 파일](licenses/upstream/sharp-linux-x64-0.35.4.txt)에 보존했다. glibc `>=2.28`, Node `>=20.9`를 manifest에서 확인했다. |
| [`@img/sharp-libvips-linux-x64`](https://registry.npmjs.org/%40img%2Fsharp-libvips-linux-x64/1.3.3) | 1.3.3 · LGPL-3.0-or-later | tarball에 LICENSE/NOTICE 없음. README의 28개 구성요소 목록과 `versions.json` 전체를 [보완 고지 파일](licenses/upstream/sharp-libvips-linux-x64-1.3.3.txt)에 보존하고, GNU LGPLv3/GPLv3 전문을 보수적으로 함께 포함했다. |

ELF 조사에서 sharp native add-on이 별도 `libvips-cpp.so.8.18.6`을 상대 RPATH로 찾고, libvips가 `$ORIGIN` RUNPATH로 glibc/C++ 런타임을 호출하는 동적 공유 라이브러리임을 확인했다. 나열된 28개 구성요소는 DT_NEEDED 목록에 별도 공유 객체로 표시되지 않는다. 각 구성요소가 libvips에 어떻게 들어갔는지는 이 ELF 정보만으로 판정하지 않는다.

LGPLv3 제4절은 library 사용/라이선스 고지, GPL·LGPL 사본 제공, 그리고 (a) 대응 소스+재결합 가능한 응용 코드 제공 또는 (b) 수정된 인터페이스 호환 library를 사용할 수 있는 적합한 공유 라이브러리 메커니즘 중 하나를 요구한다. 실제 배포 수령자와 Vercel 파일시스템에서의 교체·재링크 가능성은 확인 전이므로 보수적으로 source/relink 자료를 요구사항에 남겼다. [원문 및 ELF 증거](evidence/admin-linux-sharp-audit-20260914.json).

## 2026-09-14 Next standalone 서버 고지 패키징

`admin-web/package.json`에 `build:standalone`을 추가했다. 이 명령은 glibc 2.28 이상 Linux x64가 아니면 빌드 전에 중단하고, standalone 구성으로 빌드한 뒤 [package-standalone-notices.mjs](../../admin-web/scripts/package-standalone-notices.mjs)가 `public`과 `.next/static`을 minimal server 옆으로 복사한다. 복사된 `/third-party-notices.txt`가 원본과 같은지, Linux x64 호스트에서는 잠금 버전의 `.node`와 `.so`가 존재하는지 검증한다. `next.config.ts`는 standalone trace에 `sharp`와 플랫폼별 `@img/sharp-*` 경로를 명시해 native 파일이 빠지지 않게 한다.

Next.js standalone 서버는 `public`과 `.next/static`을 자동 복사하지 않아 직접 복사해야 한다는 [공식 지침](https://nextjs.org/docs/pages/api-reference/config/next-config-js/output)이 있다. Vercel도 native binary 빌드는 Linux x64에서 수행하도록 권장한다([Build Output API](https://vercel.com/docs/build-output-api)). 이 로컬 macOS 감사에서는 실제 Vercel/standalone 배포 빌드와 서비스 응답을 실행하지 않았다. 명령과 남은 검증은 [standalone 배포 고지 안내](ADMIN_STANDALONE_LICENSES.md)를 따른다.

## 2026-09-08 당시 보완한 원문

| 대상 | 버전 | 근거 | 적용 범위 |
| --- | --- | --- | --- |
| Next env·ESLint 플러그인·SWC Darwin ARM64·eslint-config-next | 16.3.4 | [공식 v16.3.4 소스 라이선스](https://github.com/vercel/next.js/blob/299180d3315c7ebd7b199d2b1a265b5986c5fc7d/license.md), 태그 커밋 대조 | 저장소 루트 MIT 고지 |
| Supabase functions·postgrest·realtime·storage·supabase-js | 2.95.3 | npm 각 버전의 gitHead와 [공식 소스 라이선스](https://github.com/supabase/supabase-js/blob/c74bde108626b67aed18a1baecc3202de68bf978/LICENSE) | 모노레포 루트 MIT 고지 |
| unrs-resolver·Darwin ARM64 binding | 1.11.1 | npm 각 버전의 gitHead와 [공식 소스 라이선스](https://github.com/unrs/unrs-resolver/blob/9480a90b081f2afcaeb6ca0e882d191c138dd7a3/LICENSE) | 저장소 루트 MIT 고지 |

네이티브 바이너리의 번들 라이브러리까지 위 루트 라이선스만으로 검토 완료한 것은 아니다.

## 2026-09-08 당시 집계 (이력)

설치 패키지 449개. 설치 파일 고지 567개 + README 라이선스 절 2개 + 공식 소스 보완 11개 = **고지 항목 580개**. 이전 문서의 ‘569개 + README 2개’는 README 두 개를 중복 집계한 표현이었다. 보완 전 합계는 569개이며 이번 보완 후 합계는 580개다. 패키지 수와 고지 항목 수는 다르다.

## 2026-09-08 당시 남은 항목 (이력)

- `@humanfs/types@0.15.0` — Apache-2.0
- `@img/sharp-libvips-darwin-arm64@1.3.3` — LGPL-3.0-or-later
- `@tybys/wasm-util@0.10.1` — MIT
- `@types/json5@0.0.29` — MIT
- `client-only@0.0.1` — MIT
- `keyv@4.5.4` — MIT
- `language-subtag-registry@0.3.23` — CC0-1.0
- `language-tags@1.0.9` — MIT
- `natural-compare@1.4.0` — MIT
- `stable-hash@0.0.5` — MIT

원문 미확인 10개와 현재 플랫폼에서 설치되지 않은 optional 패키지 69개는 검토가 남아 있다. sharp-libvips의 설치 README는 여러 라이브러리 및 LGPL/MPL 등 각 조건을 명시한다. 패키징 스크립트 저장소의 Apache 라이선스를 libvips 바이너리의 라이선스로 대체하지 않는다. 실제 배포 OS의 바이너리·소스 제공/재링크 등 필요한 의무는 배포 방식에 맞춰 확인해야 한다.

원문을 찾지 못한 저장소의 파일 트리도 확인했다. SPDX 이름이나 README 한 줄만 있는 경우를 완전한 원문 확인으로 세지 않았다. 이번 보완이 전체 라이선스 감사 완료를 뜻하지 않는다.

## 2026-09-08 당시 검증

`evidence/admin-license-registry-provenance-20260908.json`은 배포 버전 메타데이터, `evidence/admin-license-upstream-fetch-20260908.json`은 첫 원문 조회 결과다. `evidence/admin-license-supplements-verification-20260908.json`에서 생성 반복 시 동일 해시와 로컬 HTTP 200·응답 해시 일치를 확인했다. 생성물은 `admin-web/public/third-party-notices.txt`이며 관리자 `/legal/licenses`에서 연결한다. 최종 배포 환경에서 다시 생성·검증해야 한다.

## 후속 원문 보완 — 2026-09-08

`natural-compare@1.4.0`은 정확한 배포 커밋 README의 저작권 표기와 저자가 연결한 MIT 전문을 함께 보존했다. `@humanfs/types@0.15.0`은 정확한 커밋의 패키지 README가 선언한 Apache 2.0과 Apache 공식 전문을 보존했다. 패키지 버전을 최신 소스 라이선스로 대체하거나 저작권 연도를 추정하지 않았다.

현재 설치 449개 패키지, 원문 고지 582개, 미확인 패키지 8개다. 로컬 관리자 웹의 고지 응답은 생성 파일과 SHA-256이 일치했다. [HTTP 검증](evidence/admin-license-http-latest-20260908.json). 이전 580개/10개 결과는 당시 이력이다.

sharp의 정확한 배포 커밋에서 제3자 고지 목록을 확보했고 설치된 macOS 바이너리의 라이브러리 버전 28개를 추출했다. 저장소 자체 Apache 라이선스를 libvips 바이너리의 LGPL 고지로 잘못 대체하지 않았다. 라이브러리별 전문·재배포 의무와 실제 출시 플랫폼은 계속 검토 중이다. [네이티브 목록](evidence/sharp-native-dependencies-20260908.json). README에 MIT 한 줄만 있는 다른 패키지는 완전한 원문 확보로 계산하지 않았다.
