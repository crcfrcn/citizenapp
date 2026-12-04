<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="언어"> <strong>한국어</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="../en/README.md" lang="en" hreflang="en">English</a><br>
<a href="../es/README.md" lang="es" hreflang="es">Español</a><br>
<a href="../fr/README.md" lang="fr" hreflang="fr">Français</a><br>
<a href="../de/README.md" lang="de" hreflang="de">Deutsch</a><br>
<a href="../it/README.md" lang="it" hreflang="it">Italiano</a><br>
<a href="../pt/README.md" lang="pt" hreflang="pt">Português</a><br>
<a href="../ru/README.md" lang="ru" hreflang="ru">Русский</a><br>
<a href="../ar/README.md" lang="ar" hreflang="ar">العربية</a><br>
<a href="../hi/README.md" lang="hi" hreflang="hi">हिन्दी</a><br>
<a href="../ja/README.md" lang="ja" hreflang="ja">日本語</a><br>
<a href="../ko/README.md" lang="ko" hreflang="ko">한국어 ✓</a><br>
<a href="../id/README.md" lang="id" hreflang="id">Bahasa Indonesia</a><br>
<a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a><br>
<a href="../th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="CitizenApp 로고"></p>

# 시티즌앱 · 시티즌

**신원과 자산을 관리하고, 공무에 참여하고, 휴대폰으로 연락처와 소통하세요.**

Citizen은 iOS 및 Android용 네트워킹 애플리케이션이자 CitizenChain의 라이트 노드 클라이언트이기도 합니다. 지갑, 온체인 ID, 전송, 제안 투표, 기관 입구, 광장 및 커뮤니케이션을 하나의 제품으로 구성하여 사용자가 자신의 ID 및 권한에 따라 비즈니스를 처리할 수 있도록 합니다.

CitizenChain는 신원, 자산 및 거버넌스 사실을 전달하고, CitizenSDK는 기본 체인 및 계정 기능을 제공하며, CitizenServe는 해당 오프체인 서비스를 제공합니다. 이 애플리케이션은 상호 작용, 사용자 확인 및 결과 표시를 담당합니다.

[시작하기](#start) 시작하기 · [기능 탐색](#features) · [서명 및 결과](#signing) · [개발 및 건설](#build) · [소스 코드 탐색](#source)

![CitizenApp 인터랙션, SDK, CitizenChain 및 오프체인 서비스 부문](overview.svg)

<a id="start"></a>

## 시작하기

| 플랫폼 | 획득 및 설치 |
|---|---|
| Android | [공식 출시 페이지](https://github.com/crcfrcn/citizenapp/releases) 또는 공식 웹사이트의 공개 채널에서 서명된 APK를 얻습니다. AAB는 매장 유통에 사용됩니다. |
| iOS | 공식 홈페이지 또는 공인 테스트 유통 입구에 오픈된 매장을 이용하세요. 특정 채널은 공식 발표의 적용을 받습니다. |

소스 코드는 두 가지 모바일 플랫폼을 지원합니다. 다운로드 가능한 제품의 특정 버전은 해당 릴리스 기록의 적용을 받습니다. iOS를 설치하려면 해당 서명 및 배포 자격이 필요합니다.

1. **준비계좌입니다.** "나의 → 지갑 → 나의 지갑"에서 지갑을 생성 또는 복원하거나, 콜드월렛의 퍼블릭 계정을 추가합니다. 필요한 백업을 보관하고 장치 보호를 설정하세요.
2. **ID 보기.** "내 → 신원"에서 CID, 신원 상태 및 바인딩된 계정을 확인하십시오. 실명, 투표 또는 선거 신원이 필요한 업무는 등록국의 절차에 따라 처리됩니다.
3. **비즈니스 및 계정을 선택하세요.** 송금 또는 기타 사업을 시작할 때 지불 또는 서명 계좌를 확인하십시오. 기본 계정과 단일 거래 계정에는 고유한 목적이 있습니다.
4. **가 검토하고 승인했습니다. 로컬 계정**는 장치 인증을 사용하여 서명하고 CitizenWallet가 콜드 계정을 스캔하고 검토한 후 서명 결과를 다시 전송합니다.
5. **실제 결과를 확인하세요.** 거래, 제안 또는 비즈니스 페이지에서 확인 및 실행 결과를 확인하고, 네트워크가 복원된 후에도 완료되지 않은 항목을 계속 쿼리합니다.

지갑을 생성한다고 해서 시민권이나 투표 자격이 자동으로 부여되는 것은 아닙니다. 실제 자격은 신원 유효성, 계정 구속력, 투표 범위 및 해당 제안 규칙에 따라 결정됩니다.

<a id="features"></a>

## 당신이 할 수 있는 일

| 입구 또는 기능 | 주요 목적 |
|---|---|
| 나의 → 정체성 | CID, 신원 상태, 바인딩된 계정, 지원되는 신원 확인 및 바인딩 변경 |
| 나의 → 지갑 | 지갑 및 파생 계정, 기본 계정, 주소 QR 코드, 잔액 및 기록 |
| 자산 및 거래 | 결제계좌 선택, 결제주소 입력 또는 스캔, 이체 및 결과 확인 |
| 개인을 위한 다중 서명 | 회원 및 임계값 보기, 승인된 제안 및 공동 자금 조달 문제 처리 |
| OnChina | 조직 및 임기를 확인하고, 제안을 확인하고, 적격한 거버넌스 및 투표에 참여하세요. |
| 광장 | 추천 콘텐츠, 팔로우 콘텐츠, 캠페인 콘텐츠를 찾아보고, 이미지, 비디오, 기사를 게시하고, 초안 및 게시된 콘텐츠를 관리하세요. |
| 채팅 및 연락처 | 연락처, 메시지, 미디어, 통화 및 대화를 관리합니다. |
| 나의 → 회원｜구독 | 회원, 크리에이터 가입 및 해당 서비스 상태 |
| 내 → 설정 | 앱 잠금, 비공개 메시지 범위, 홈페이지 공개 범위, 블랙리스트 등 |

청산은행의 해당 포털에서는 현재 지원하는 업무에 따라 바인딩, 예금, 출금, 대체 등을 처리합니다. Stablecoin 충전을 위해서는 자산, 네트워크, 결제 정보, 실제 결제 결과를 확인해야 합니다. 충전정보 서명 확인과 실제 결제는 별도로 진행됩니다.

<a id="signing"></a>

## 이용자 확인부터 사업완료까지

![계정 준비, 서비스 선택, 콘텐츠 검증, 개인 권한 부여, 쿼리 결과 사용 처리](workflow.svg)

초기 서명에는 두 개의 장치가 사용됩니다. CitizenApp는 비즈니스를 시작하고 요청 코드를 표시하고, CitizenWallet는 오프라인으로 검토 및 서명하며, 앱은 응답 코드를 다시 스캔하여 계속 제출하고 쿼리합니다. 사용자 개인 키는 레지스트리나 일반 오프체인 서비스로 전달되지 않습니다.

온체인 트랜잭션은 **준비, 서명, 제출, 최종 확인 및 실행 결과**를 구분합니다. 서비스 계정 취소, CID 온체인 상태 및 지갑 자산은 별도로 처리됩니다. 바인딩된 계정을 변경할 경우 원래 계정 승인 및 대상 계정 확인도 완료해야 합니다.

커뮤니케이션과 공개는 서로 다른 데이터 범위를 갖습니다. 채팅은 해당 통신 모듈의 암호화 및 장치 프로세스를 사용합니다. 아바타, 스퀘어 콘텐츠, 주소록 및 알림은 각각의 권한 및 저장 규칙에 따라 처리됩니다. 지갑 백업과 채팅 기록 복구는 각각의 데이터에 의존하며 서로를 대체할 수 없습니다.

<a id="build"></a>

## 개발, 구축 및 제공

이 애플리케이션은 Flutter/Dart를 사용하며 비즈니스에 따라 Dart 작업 공간으로 분할됩니다. 계정, 거래, 서명, 라이트 클라이언트 및 코드 스캔 기능은 CitizenSDK를 사용하며 기본 채팅 부분은 `chat/mls/`에 있습니다.

### 소스코드 준비

네이티브 개발은 각각 공유 언어, 프로토콜 및 SDK 네이티브 리소스를 제공하는 인접한 `citizenchain/` 및 `citizensdk/` 체크아웃을 사용합니다. 버전 및 잠금 파일은 대상 전달과 일치해야 합니다. 공식 자동화는 프로세스에 따라 검증된 SDK 및 CitizenChain 데이터를 선택합니다.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

먼저 Flutter, Rust, Node.js, Android SDK/NDK 또는 Xcode/CocoaPods의 선언된 버전과 동일한 버전의 SDK 네이티브 패키지를 준비합니다. 종속성 항목 [pubspec.yaml](../../../../pubspec.yaml)를 참조하세요. 도구 및 플랫폼 어셈블리는 [스크립트를 작성하세요](../../../../scripts/build.mjs), [제품 주장](../../../../scripts/config.mjs) 및 [워크플로우](../../../../.github/workflows/).

현재 로컬 컴파일 항목은 다음과 같습니다.

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

한 번에 하나의 플랫폼을 선택하세요. 이 항목은 독립적인 `build/<平台>/` 프로젝트를 사용하여 코드에 선언된 기본 도구 환경을 지향하며 기존 프로젝트를 다루지 않습니다. 후속 서명, 설치 및 사용을 위해 `TATA_COMPILE`를 출력합니다. iOS 기본 컴파일은 서명되지 않은 애플리케이션 제품을 사용합니다. 공식 APK/AAB, IPA, 스토어 서명 및 출시는 해당 워크플로에 따라 완료됩니다.

전체 프로젝트는 또한 원본 체인 사양, 백서 일러스트레이션, 언어 리소스, 충전 페이지 스크립트 및 기본 라이브러리로 구성됩니다. Flutter 컴파일을 실행하는 것만으로는 이러한 전달 리소스가 완전하다는 것을 증명할 수 없습니다.

### 검사 및 장비 승인

제품 테스트 입구는 [`lib/test/run.mjs`](../../../../lib/test/run.mjs)입니다. 호스트 그룹은 절대 `WORK` 디렉터리에 대한 단독 액세스가 필요하며 장치 그룹은 격리된 장치와 준비된 제품도 명시적으로 제공해야 합니다. 호스트 확인, 컴파일, 기본, 종단 간 및 성능 그룹은 별도로 처리됩니다. 장치 테스트에서는 실제 자산이나 불특정 과거 비즈니스 운영을 사용해서는 안 됩니다.

<a id="source"></a>

## 소스 코드 탐색

| 경로 | 책임 |
|---|---|
| [`lib/`](../../../../lib/) | 애플리케이션 실행, 탐색, 보안 및 테스트 예약 |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | 지갑 페이지, 온체인 거래 및 체인 읽기 액세스 |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | 사용자 프로필, 신원, 멤버십 및 기관 홍보 포털 |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | 기관 자금과의 개인 다중 서명 상호 작용 |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | 통신, 네트워크 프로토콜 및 로컬 스토리지 |
| [`8964/`](../../../../8964/) | 광장과 창조 |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | 결제 청산 및 충전 상호작용 |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | 플랫폼 기본 입력 및 장치 기능 |

## 문서 및 관련 제품

[제품 기능 설명](../../../../CitizenApp.md) · [CitizenChain 및 백서](https://github.com/crcfrcn/citizenchain) · [오프라인CitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

실제 비즈니스는 대상 체인, 서버 및 설치된 버전에서 지원하는 기능에 따라 달라집니다. 독립적인 자체 코드는 [MIT](../../../../LICENSE)를 채택하고 타사 종속 코드와 파생 코드는 각각의 라이센스를 유지합니다.

---

이 번역은 기계 번역입니다. 명령, 경로 및 인터페이스 이름은 동일하게 유지되며 기술적 의미는 원래 중국어 간체 텍스트에 따릅니다. [简体中文](../../../../README.md)
