# 관리자 standalone 서버 고지 패키징

이 안내는 관리자의 standalone Node 서버 산출물에 third-party 고지 파일과 Next 정적 파일을 함께 넣는 방법을 정의한다. 표준 `npm run build` 동작은 유지하며 standalone 빌드만 별도로 실행한다.

## 빌드

Vercel native 바이너리 대상과 맞추려면 glibc 2.28 이상인 Linux x64 호스트에서 다음을 실행한다.

```sh
cd admin-web
npm run build:standalone
```

명령은 다른 OS/CPU 또는 glibc 2.28 미만인 호스트에서 빌드 전에 중단한다. standalone 모드로 `next build`를 실행한 뒤 `scripts/package-standalone-notices.mjs`가 공개 파일을 패키지에 복사하고 대조한다. 앱 코드나 의존성 버전은 변경하지 않는다.

## 산출물 검증

Next standalone minimal server는 `public`과 `.next/static`을 기본 복사하지 않는다. 패키징 스크립트는 이 두 디렉터리를 minimal `server.js`와 나란한 앱 디렉터리에 복사하고, `public/third-party-notices.txt`의 SHA-256이 원본과 같은지 확인한다. 이 파일은 standalone 서버에서 `/third-party-notices.txt`로 제공되며 관리자 `/legal/licenses` 화면의 기존 링크 대상이다.

`next.config.ts`는 output tracing에 `sharp`와 설치된 `@img/sharp-*` 파일을 추가한다. Linux x64 패키징 시 스크립트는 standalone 안에 다음 잠금 버전 파일이 있어야 통과한다.

- `node_modules/@img/sharp-linux-x64/lib/sharp-linux-x64-0.35.4.node`
- `node_modules/@img/sharp-libvips-linux-x64/lib/libvips-cpp.so.8.18.6`

패키지 루트의 `ADMIN-DEPLOYMENT-NOTICES.json`에는 빌드 호스트, lockfile 해시, 고지 파일 해시, native 파일 포함 결과가 기록된다. standalone server를 시작한 뒤 `/third-party-notices.txt`의 응답 해시를 이 기록 및 `admin-web/public/third-party-notices.txt`와 대조한다.

Vercel의 기본 Next 배포와 standalone 배포는 서로 다른 산출 경로다. 이 standalone 스크립트가 Vercel 최종 산출물 검증을 대신하지 않는다. 실제 Vercel 빌드 후에는 같은 고지 URL, sharp/libvips 파일, lockfile 해시를 최종 함수 패키지에서 확인한다. Vercel은 native binary 의존 프로젝트를 Linux x64에서 빌드하도록 권장한다([공식 Build Output API 문서](https://vercel.com/docs/build-output-api)).

## sharp/libvips LGPL 보수적 의무

Linux x64 sharp 애드온은 별도 `libvips-cpp.so.8.18.6`에 동적으로 연결된다. 수집된 tarball에는 sharp의 Apache-2.0 LICENSE, libvips의 LGPL-3.0-or-later 선언과 28개 번들 구성요소 목록이 있다. 해당 고지 파일에는 패키지 원문과 GNU LGPLv3·GPLv3 전문이 포함된다.

실제 서비스 패키지에서 라이브러리를 교체할 수 있는지, 수령자가 배포 파일을 받는지, 그리고 Vercel에서 수정 버전을 다시 링크·실행할 수 있는지는 확인하지 않았다. 따라서 서버 실행만으로 의무가 없다고 판단하지 않는다. 배포 전에 다음 둘 중 적용되는 LGPL 경로를 증명하고 자료를 제공해야 한다.

1. libvips 및 적용되는 LGPL 구성요소의 대응 소스, 결합 응용 코드와 재링크 방법을 수령자가 사용할 수 있게 제공한다.
2. 별도 공유 라이브러리 경로를 보존하고, 인터페이스 호환 수정 라이브러리로 교체해 정상 실행할 수 있음을 배포 환경에서 입증한다.

LGPLv3 제4절의 고지·GPL/LGPL 사본·수정 허용 조건과 적용되는 설치 정보 조건은 [GNU LGPLv3 원문](https://www.gnu.org/licenses/lgpl-3.0.txt)을 따른다. 현재 고지 파일 포함은 완료했지만 대응 소스 제공 경로와 최종 Vercel 파일시스템의 교체 가능성은 아직 완료된 것으로 기록하지 않는다. 상세 tarball·동적 연결 대조는 [Linux sharp 감사 증거](evidence/admin-linux-sharp-audit-20260914.json)에 있다.
