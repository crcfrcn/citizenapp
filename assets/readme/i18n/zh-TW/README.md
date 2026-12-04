<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="語言"> <strong>繁體中文</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文 ✓</a><br>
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
<a href="../ko/README.md" lang="ko" hreflang="ko">한국어</a><br>
<a href="../id/README.md" lang="id" hreflang="id">Bahasa Indonesia</a><br>
<a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a><br>
<a href="../th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="公民 App 標誌"></p>

# CitizenApp · 公民

**在手機上管理身分與資產，參與公共事務，與聯絡人交流。**

公民是針對 iOS、Android 的連網應用，也是公民鏈的輕節點客戶端。它將錢包、鏈上身分、轉帳、提案投票、機構入口、廣場與通訊組織在同一個產品中，讓用戶以自己的身分與授權辦理業務。

公民鏈承載身分、資產與治理事實，公民 SDK 提供鏈與帳戶基礎能力，公民服務端提供對應鏈下服務；本應用程式負責互動、使用者確認與結果展示。

[開始使用](#start) · [功能導航](#features) · [簽名與結果](#signing) · [開發與構建](#build) · [原始碼導航](#source)

![公民 App 的交互、SDK、公民鏈與鏈下服務分工](overview.svg)

<a id="start"></a>

## 開始使用

| 平台 | 取得與安裝 |
|---|---|
| Android | 從[正式發布頁面](https://github.com/crcfrcn/citizenapp/releases)或官網已開放管道獲取簽名 APK；AAB 用於商店分發 |
| iOS | 使用官網已開放的商店或授權測試分發入口；具體管道以正式公告為準 |

原始碼支援兩個行動平台，具體版本的可下載產物以對應發布記錄為準。 iOS 安裝需要適用的簽章和分發資格。

1. **准备账户。** 在「我的 → 錢包 → 我的錢包」創建或恢復錢包，也可以添加冷錢包的公開帳戶。保存必要备份，并设置设备保护。
2. **查看身分。** 在「我的 → 身分」查看公民號、身分狀態和綁定帳戶；需要實名、投票或參選身分的業務按註冊局流程辦理。
3. **選擇業務與帳戶。** 啟動轉帳或其他業務時，核對本次付款或簽署帳戶；預設帳戶和單一交易帳戶有各自用途。
4. **審閱並授權。** 本機帳號使用設備授權簽名，冷帳戶由公民錢包掃碼審閱並回傳簽名結果。
5. **查看真實結果。** 在交易、提案或商業頁面查看確認及執行結果，網路恢復後繼續查詢未完成事項。

創建錢包不會自動授予公民身份或投票資格；實際資格由身份有效性、帳戶綁定、投票範圍和相應提案規則決定。

<a id="features"></a>

## 你可以做什麼

| 入口或功能 | 主要用途 |
|---|---|
| 我的 → 身份 | 公民號、身分狀態、綁定帳戶、支援的身份確認及換綁 |
| 我的 → 錢包 | 錢包與派生帳戶、預設帳戶、地址二維碼、餘額與記錄 |
| 資產與交易 | 選擇付款帳戶、填寫或掃描收款地址、轉帳及結果查詢 |
| 個人多簽 | 查看成員與閾值，辦理獲授權的提案和共同資金事項 |
| 鏈上中國 | 查詢機構與任職，查看提案，參與有資格的治理和投票 |
| 廣場 | 瀏覽推薦、追蹤及競選內容，發布圖文、影片與文章，管理草稿及已發佈內容 |
| 聊天與通訊錄 | 管理聯絡人、訊息、媒體、通話與會話 |
| 我的 → 會員｜訂閱 | 會員、創作者訂閱及對應服務狀態 |
| 我的 → 設定 | 應用程式鎖定、私訊範圍、主頁可見範圍和黑名單等 |

清算行相關入口按目前支援的業務辦理綁定、存入、取出和更換。穩定幣儲值須核對資產、網路、收款資訊及實際付款結果；確認儲值資訊的簽章與實際付款分別完成。

<a id="signing"></a>

## 從使用者確認到業務完成

![準備賬戶、選擇業務、核對內容、本人授權、查詢結果的使用流程](workflow.svg)

冷簽使用兩個裝置：公民 App 發起業務並展示請求碼，公民錢包離線審閱和簽名，App 回掃回應碼後繼續提交與查詢。用戶私鑰不交給註冊局或普通鏈下服務。

鏈上交易區分**準備、簽署、提交、最終確認和執行結果**。服務帳號註銷、公民號鏈上狀態與錢包資產分別處理；更換綁定帳戶也須完成原帳戶授權和目標帳戶確認。

通訊與公開內容具有不同的資料範圍。聊天使用所屬通訊模組的加密和裝置流程；頭像、廣場內容、通訊錄及通知依各自權限和儲存規則處理。錢包備份與聊天歷史的恢復分別依賴各自資料，不能互相取代。

<a id="build"></a>

## 開發、建置與交付

應用程式採用 Flutter / Dart，依業務分割為 Dart workspace；帳號、交易、簽章、輕客戶端和掃碼能力消費 CitizenSDK，聊天原生部分位於 `chat/mls/`。

### 原始碼準備

本機開發使用相鄰的 `citizenchain/` 與 `citizensdk/` 檢出，分別提供共享語言、協定與 SDK 原生資源；版本和鎖定檔案須與目標交付相符。正式自動化依其流程選擇已驗證 SDK 及公民鏈資料。

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

先準備聲明版本的 Flutter、Rust、Node.js、Android SDK/NDK 或 Xcode/CocoaPods，以及同版 SDK 原生套件。依賴入口見[pubspec.yaml](../../../../pubspec.yaml)，工具與平台組裝見[構建腳本](../../../../scripts/build.mjs)、[產品聲明](../../../../scripts/config.mjs)和[工作流](../../../../.github/workflows/)。

目前本機編譯入口為：

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

每次選擇一個平台。此入口面向代碼中聲明的本機工具環境，使用獨立 `build/<平台>/` 工程，現有工程不涵蓋。它輸出 `TATA_COMPILE` 供後續簽章、安裝消費；iOS 本機編譯使用未簽章應用產物。正式 APK/AAB、IPA、商店簽名與發布對應工作流程完成。

完整工程也會組裝原樣鏈規、白皮書配圖、語言資源、儲值頁面腳本及原生函式庫；單獨執行 Flutter 編譯不能證明這些交付資源完整。

### 檢查與設備驗收

產品測試入口為 [`lib/test/run.mjs`](../../../../lib/test/run.mjs)。宿主組要求獨佔的絕對 `WORK` 目錄，設備組也須明確提供隔離設備和已準備產物。主機檢查、編譯、原生、端對端與效能組分別處理；設備測試不應使用真實資產或未經指定的歷史業務操作。

<a id="source"></a>

## 原始碼導航

| 路徑 | 職責 |
|---|---|
| [`lib/`](../../../../lib/) | 應用程式啟動、導航、安全性與測試調度 |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | 錢包頁面、鏈上交易與鏈讀取接入 |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | 使用者資料、身分、會員及機構公共事務入口 |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | 個人多簽與機構資金交互 |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | 通訊、網路協定及本機存儲 |
| [`8964/`](../../../../8964/) | 廣場與創作 |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | 清算支付與儲值交互 |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | 平台原生輸入與設備能力 |

## 文件與相關產品

[產品功能說明](../../../../CitizenApp.md) · [公民鏈與白皮書](https://github.com/crcfrcn/citizenchain) · [離線公民錢包](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

實際業務以目標鏈、服務端和所安裝版本支援的能力為準。獨立自有程式碼採用 [MIT](../../../../LICENSE)，第三方依賴及衍生程式碼保留各自授權。

---

本譯文為機器翻譯稿；指令、路徑和介面名稱保持原樣，技術意義以簡體中文原文為準。 [简体中文](../../../../README.md)
