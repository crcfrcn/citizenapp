<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="assets/readme/language.svg" width="18" height="18" alt="语言"> <strong>简体中文</strong></summary>

<p>
<a href="README.md" lang="zh-CN" hreflang="zh-CN">简体中文 ✓</a><br>
<a href="assets/readme/i18n/zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="assets/readme/i18n/en/README.md" lang="en" hreflang="en">English</a><br>
<a href="assets/readme/i18n/es/README.md" lang="es" hreflang="es">Español</a><br>
<a href="assets/readme/i18n/fr/README.md" lang="fr" hreflang="fr">Français</a><br>
<a href="assets/readme/i18n/de/README.md" lang="de" hreflang="de">Deutsch</a><br>
<a href="assets/readme/i18n/it/README.md" lang="it" hreflang="it">Italiano</a><br>
<a href="assets/readme/i18n/pt/README.md" lang="pt" hreflang="pt">Português</a><br>
<a href="assets/readme/i18n/ru/README.md" lang="ru" hreflang="ru">Русский</a><br>
<a href="assets/readme/i18n/ar/README.md" lang="ar" hreflang="ar">العربية</a><br>
<a href="assets/readme/i18n/hi/README.md" lang="hi" hreflang="hi">हिन्दी</a><br>
<a href="assets/readme/i18n/ja/README.md" lang="ja" hreflang="ja">日本語</a><br>
<a href="assets/readme/i18n/ko/README.md" lang="ko" hreflang="ko">한국어</a><br>
<a href="assets/readme/i18n/id/README.md" lang="id" hreflang="id">Bahasa Indonesia</a><br>
<a href="assets/readme/i18n/vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a><br>
<a href="assets/readme/i18n/th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="assets/readme/i18n/tr/README.md" lang="tr" hreflang="tr">Türkçe</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="assets/logo/icon192.png" width="96" alt="公民 App 标志"></p>

# CitizenApp · 公民

**在手机上管理身份与资产，参与公共事务，与联系人交流。**

公民是面向 iOS、Android 的联网应用，也是公民链的轻节点客户端。它将钱包、链上身份、转账、提案投票、机构入口、广场与通信组织在同一个产品中，让用户按自己的身份与授权办理业务。

公民链承载身份、资产和治理事实，公民 SDK 提供链与账户基础能力，公民服务端提供相应链下服务；本应用负责交互、用户确认与结果展示。

[开始使用](#start) · [功能导航](#features) · [签名与结果](#signing) · [开发与构建](#build) · [源码导航](#source)

![公民 App 的交互、SDK、公民链与链下服务分工](assets/readme/overview.svg)

<a id="start"></a>

## 开始使用

| 平台 | 获取与安装 |
|---|---|
| Android | 从[正式发布页面](https://github.com/crcfrcn/citizenapp/releases)或官网已开放渠道获取签名 APK；AAB 用于商店分发 |
| iOS | 使用官网已开放的商店或授权测试分发入口；具体渠道以正式公告为准 |

源码支持两个移动平台，具体版本的可下载产物以对应发布记录为准。iOS 安装需要适用的签名和分发资格。

1. **准备账户。** 在“我的 → 钱包 → 我的钱包”创建或恢复钱包，也可以添加冷钱包的公开账户。保存必要备份，并设置设备保护。
2. **查看身份。** 在“我的 → 身份”查看公民号、身份状态和绑定账户；需要实名、投票或参选身份的业务按注册局流程办理。
3. **选择业务与账户。** 发起转账或其他业务时，核对本次付款或签名账户；默认账户和单次交易账户有各自用途。
4. **审阅并授权。** 本机账户使用设备授权签名，冷账户由公民钱包扫码审阅并回传签名结果。
5. **查看真实结果。** 在交易、提案或业务页面查看确认及执行结果，网络恢复后继续查询未完成事项。

创建钱包不会自动授予公民身份或投票资格；实际资格由身份有效性、账户绑定、投票范围和相应提案规则决定。

<a id="features"></a>

## 你可以做什么

| 入口或功能 | 主要用途 |
|---|---|
| 我的 → 身份 | 公民号、身份状态、绑定账户、支持的身份确认及换绑 |
| 我的 → 钱包 | 钱包与派生账户、默认账户、地址二维码、余额与记录 |
| 资产与交易 | 选择付款账户、填写或扫描收款地址、转账及结果查询 |
| 个人多签 | 查看成员与阈值，办理获授权的提案和共同资金事项 |
| 链上中国 | 查询机构与任职，查看提案，参与有资格的治理和投票 |
| 广场 | 浏览推荐、关注和竞选内容，发布图文、视频与文章，管理草稿及已发布内容 |
| 聊天与通讯录 | 管理联系人、消息、媒体、通话与会话 |
| 我的 → 会员｜订阅 | 会员、创作者订阅及对应服务状态 |
| 我的 → 设置 | 应用锁、私信范围、主页可见范围和黑名单等 |

清算行相关入口按当前支持的业务办理绑定、存入、取出和更换。稳定币充值须核对资产、网络、收款信息和实际付款结果；确认充值信息的签名与实际付款分别完成。

<a id="signing"></a>

## 从用户确认到业务完成

![准备账户、选择业务、核对内容、本人授权、查询结果的使用流程](assets/readme/workflow.svg)

冷签使用两个设备：公民 App 发起业务并展示请求码，公民钱包离线审阅和签名，App 回扫响应码后继续提交与查询。用户私钥不交给注册局或普通链下服务。

链上交易区分**准备、签名、提交、最终确认和执行结果**。服务账号注销、公民号链上状态与钱包资产分别处理；更换绑定账户也须完成原账户授权和目标账户确认。

通信与公开内容具有不同的数据范围。聊天使用所属通信模块的加密和设备流程；头像、广场内容、通讯录及通知按各自权限和存储规则处理。钱包备份与聊天历史的恢复分别依赖各自资料，不能相互替代。

<a id="build"></a>

## 开发、构建与交付

应用采用 Flutter / Dart，按业务拆分为 Dart workspace；账户、交易、签名、轻客户端和扫码能力消费 CitizenSDK，聊天原生部分位于 `chat/mls/`。

### 源码准备

本机开发使用相邻的 `citizenchain/` 与 `citizensdk/` 检出，分别提供共享语言、协议与 SDK 原生资源；版本和锁文件须与目标交付匹配。正式自动化按其流程选择已验证 SDK 及公民链资料。

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

先准备声明版本的 Flutter、Rust、Node.js、Android SDK/NDK 或 Xcode/CocoaPods，以及同版 SDK 原生包。依赖入口见 [pubspec.yaml](pubspec.yaml)，工具与平台装配见[构建脚本](scripts/build.mjs)、[产品声明](scripts/config.mjs)和[工作流](.github/workflows/)。

当前本机编译入口为：

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

每次选择一个平台。此入口面向代码中声明的本机工具环境，使用独立 `build/<平台>/` 工程，现有工程不覆盖。它输出 `TATA_COMPILE` 供后续签名、安装消费；iOS 本机编译使用未签名应用产物。正式 APK/AAB、IPA、商店签名与发布按对应工作流完成。

完整工程还会装配原样链规、白皮书配图、语言资源、充值页面脚本及原生库；单独执行 Flutter 编译不能证明这些交付资源完整。

### 检查与设备验收

产品测试入口为 [`lib/test/run.mjs`](lib/test/run.mjs)。宿主组要求独占的绝对 `WORK` 目录，设备组还须显式提供隔离设备和已准备产物。主机检查、编译、原生、端到端与性能组分别处理；设备测试不应使用真实资产或未经指定的历史业务操作。

<a id="source"></a>

## 源码导航

| 路径 | 职责 |
|---|---|
| [`lib/`](lib/) | 应用启动、导航、安全与测试调度 |
| [`wallet/`](wallet/)、[`onchain/`](onchain/)、[`chain/`](chain/) | 钱包页面、链上交易与链读取接入 |
| [`user/`](user/)、[`citizen/`](citizen/) | 用户资料、身份、会员及机构公共事务入口 |
| [`personal/`](personal/)、[`multisig/`](multisig/) | 个人多签与机构资金交互 |
| [`chat/`](chat/)、[`network/`](network/)、[`storage/`](storage/) | 通信、网络协议及本机存储 |
| [`8964/`](8964/) | 广场与创作 |
| [`offchain/`](offchain/)、[`topup/`](topup/) | 清算支付与充值交互 |
| [`android/`](android/)、[`ios/`](ios/) | 平台原生输入与设备能力 |

## 文档与相关产品

[产品功能说明](CitizenApp.md) · [公民链与白皮书](https://github.com/crcfrcn/citizenchain) · [离线公民钱包](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

实际业务以目标链、服务端和所安装版本支持的能力为准。独立自有代码采用 [MIT](LICENSE)，第三方依赖及衍生代码保留各自许可。
