<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Language"> <strong>English</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="../en/README.md" lang="en" hreflang="en">English ✓</a><br>
<a href="../es/README.md" lang="es" hreflang="es">Español</a><br>
<a href="../fr/README.md" lang="fr" hreflang="fr">Français</a><br>
<a href="../de/README.md" lang="de" hreflang="de">Deutsch</a><br>
<a href="../it/README.md" lang="it" hreflang="it">Italiano</a><br>
<a href="../pt/README.md" lang="pt" hreflang="pt">Português</a><br>
<a href="../ru/README.md" lang="ru" hreflang="ru">Русский</a><br>
<a href="../ar/README.md" lang="ar" hreflang="ar">العربية</a><br>
<a href="../hi/README.md" lang="hi" hreflang="hi">हिन्दी</a><br>
<a href="../ja/README.md" lang="ja" hreflang="ja">日本語</a><br>
<a href="../ko/README.md" lang="ko" hreflang="ko">한국어</a><br>
<a href="../id/README.md" lang="id" hreflang="id">Bahasa Indonesia</a><br>
<a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a><br>
<a href="../th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="CitizenApp logo"></p>

# CitizenApp

**Manage identity and assets, participate in public affairs, and communicate with contacts on your mobile phone.**

Citizen is a networking application for iOS and Android, and is also the light node client of CitizenChain. It organizes wallets, on-chain identities, transfers, proposal voting, institutional entrances, squares and communications into one product, allowing users to handle business according to their own identities and authorizations.

CitizenChain carries identity, assets and governance facts, CitizenSDK provides basic chain and account capabilities, and CitizenServe provides corresponding off-chain services; this application is responsible for interaction, user confirmation and result display.

[Get started](#start) · [Feature navigation](#features) · [Signing and results](#signing) · [Development and builds](#build) · [Source code navigation](#source)

![CitizenApp interactions and the responsibilities of the SDK, CitizenChain and off-chain services](overview.svg)

<a id="start"></a>

## Get started

| Platform | Obtain and install |
|---|---|
| Android | Obtain the signed APK from the [Official releases](https://github.com/crcfrcn/citizenapp/releases) or the official website’s open channels; AAB is used for store distribution |
| iOS | Use the store that has been opened on the official website or the authorized test distribution entrance; the specific channels are subject to the official announcement. |

The source code supports two mobile platforms. The specific version of the downloadable product is subject to the corresponding release record. iOS installation requires applicable signing and distribution qualifications.

1. **preparation account.** Create or restore a wallet in "My → Wallet → My Wallet", or add a public account of the cold wallet. Keep necessary backups and set up device protection.
2. **View identity.** Check CID, identity status and bound account in "My → Identity"; business that requires real name, voting or election identity shall be handled according to the procedures of the registration bureau.
3. **Select business and account.** When initiating a transfer or other business, check the payment or signature account; the default account and single transaction account have their own purposes.
4. Reviewed and authorized by **. The local account** uses device authorization to sign, and the cold account is scanned and reviewed by CitizenWallet and the signature result is sent back.
5. **View real results.** Check the confirmation and execution results on the transaction, proposal or business page, and continue to query unfinished items after the network is restored.

Creating a wallet does not automatically confer citizenship or voting eligibility; actual eligibility is determined by identity validity, account binding, voting scope, and corresponding proposal rules.

<a id="features"></a>

## what you can do

| entrance or function | Main purpose |
|---|---|
| my → identity | CID, identity status, bound account, supported identity confirmation and binding change |
| My → Wallet | Wallet and derived account, default account, address QR code, balance and records |
| Assets and Transactions | Select payment account, fill in or scan payment address, transfer and check results |
| Multiple signatures for individuals | View members and thresholds, handle authorized proposals and co-funding matters |
| OnChina | Check the organization and tenure, view proposals, and participate in eligible governance and voting |
| square | Browse recommended, followed and campaign content, publish images, videos and articles, and manage draft and published content |
| Chat and Contacts | Manage contacts, messages, media, calls and conversations |
| My → Member｜Subscribe | Member, creator subscription and corresponding service status |
| My → Settings | App lock, private message range, home page visibility range, blacklist, etc. |

The relevant portal of the clearing bank handles binding, deposit, withdrawal and replacement according to the currently supported business. Stablecoin recharge requires checking assets, network, payment information and actual payment results; confirming the signature of the recharge information and actual payment are completed separately.

<a id="signing"></a>

## From user confirmation to business completion

![Prepare an account, choose a task, review the details, authorize it and check the result](workflow.svg)

Two devices are used for cold signing: CitizenApp initiates business and displays the request code, CitizenWallet reviews and signs offline, and App scans back the response code to continue submitting and querying. User private keys are not handed over to the registry or ordinary off-chain services.

On-chain transactions distinguish **preparation, signature, submission, final confirmation and execution result**. Service account cancellation, CID on-chain status and wallet assets are handled separately; when changing a bound account, original account authorization and target account confirmation must also be completed.

Communications and disclosures have different data scopes. Chat uses the encryption and device processes of the corresponding communication module; avatars, square content, address books and notifications are processed according to their respective permissions and storage rules. Wallet backup and chat history recovery rely on their own data and cannot replace each other.

<a id="build"></a>

## Develop, build and deliver

The application uses Flutter / Dart and is split into Dart workspace according to business; accounts, transactions, signatures, light clients and code scanning capabilities consume CitizenSDK, and the native chat part is located at `chat/mls/`.

### Source code preparation

Native development uses adjacent `citizenchain/` and `citizensdk/` checkouts, which provide shared language, protocol, and SDK native resources respectively; version and lock files must match the target delivery. Formal automation selects the verified SDK and CitizenChain data according to its process.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

First prepare the declared version of Flutter, Rust, Node.js, Android SDK/NDK or Xcode/CocoaPods, as well as the SDK native package of the same version. See dependency entry [pubspec.yaml](../../../../pubspec.yaml), for tool and platform assembly see [Build script](../../../../scripts/build.mjs), [Product configuration](../../../../scripts/config.mjs) and [Workflows](../../../../.github/workflows/).

The current local compilation entry is:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Choose one platform at a time. This entry is oriented to the native tool environment declared in the code, using the independent `build/<平台>/` project, and does not cover existing projects. It outputs `TATA_COMPILE` for subsequent signing, installation and consumption; iOS native compilation uses unsigned application products. Official APK/AAB, IPA, store signing and release are completed according to the corresponding workflow.

The complete project will also be assembled with the original chain specifications, white paper illustrations, language resources, recharge page scripts and native libraries; executing Flutter compilation alone cannot prove that these delivery resources are complete.

### Inspection and equipment acceptance

The product test entrance is [`lib/test/run.mjs`](../../../../lib/test/run.mjs). The host group requires exclusive access to the absolute `WORK` directory, and the device group must also explicitly provide isolated devices and prepared products. Host check, compilation, native, end-to-end and performance groups are handled separately; device testing should not use real assets or unspecified historical business operations.

<a id="source"></a>

## Source code navigation

| path | Responsibilities |
|---|---|
| [`lib/`](../../../../lib/) | Application launch, navigation, security and test scheduling |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Wallet page, on-chain transactions and chain reading access |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | User profile, identity, membership and institutional public affairs portal |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Personal multi-signature interaction with institutional funds |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Communications, network protocols and local storage |
| [`8964/`](../../../../8964/) | Square and Creation |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Clearing payment and recharge interaction |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Platform native input and device capabilities |

## Documentation and related products

[Product feature guide](../../../../CitizenApp.md) · [CitizenChain and the whitepaper](https://github.com/crcfrcn/citizenchain) · [OfflineCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

The actual business is subject to the capabilities supported by the target chain, server and installed version. The independent own code adopts [MIT](../../../../LICENSE), and third-party dependent and derived codes retain their respective licenses.

---

Machine-translated draft. Commands, paths and API identifiers are preserved. Refer to the Simplified Chinese source for technical meaning. [简体中文](../../../../README.md)
