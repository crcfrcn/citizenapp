<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Ngôn ngữ"> <strong>Tiếng Việt</strong></summary>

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
<a href="../ko/README.md" lang="ko" hreflang="ko">한국어</a><br>
<a href="../id/README.md" lang="id" hreflang="id">Bahasa Indonesia</a><br>
<a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt ✓</a><br>
<a href="../th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="Logo CitizenApp"></p>

# CitizenApp · Công dân

**Quản lý danh tính và tài sản, tham gia vào các vấn đề công cộng và liên lạc với các liên hệ trên điện thoại di động của bạn.**

Citizen là một ứng dụng mạng dành cho iOS và Android, đồng thời cũng là ứng dụng khách nút nhẹ của CitizenChain. Nó tổ chức ví, danh tính trên chuỗi, chuyển khoản, bỏ phiếu đề xuất, lối vào tổ chức, hình vuông và thông tin liên lạc thành một sản phẩm, cho phép người dùng xử lý công việc kinh doanh theo danh tính và ủy quyền của riêng họ.

CitizenChain mang thông tin nhận dạng, tài sản và quản trị, CitizenSDK cung cấp các khả năng tài khoản và chuỗi cơ bản và CitizenServe cung cấp các dịch vụ ngoài chuỗi tương ứng; ứng dụng này chịu trách nhiệm tương tác, xác nhận người dùng và hiển thị kết quả.

[Bắt đầu](#start) · [Điều hướng chức năng](#features) · [Chữ ký và kết quả](#signing) · Phát triển và xây dựng [Phát triển và xây dựng](#build) · Điều hướng mã nguồn [Điều hướng mã nguồn](#source)

Tương tác của ![CitizenApp Bộ phận Tương tác, SDK, CitizenChain và Dịch vụ Ngoài chuỗi](overview.svg)

<a id="start"></a>

## Bắt đầu

| Nền tảng | Lấy và cài đặt |
|---|---|
| Android | Nhận APK đã ký từ trang phát hành chính thức [Trang phát hành chính thức](https://github.com/crcfrcn/citizenapp/releases) hoặc các kênh mở của trang web chính thức; AAB được sử dụng để phân phối cửa hàng |
| iOS | Sử dụng cửa hàng đã được mở trên trang web chính thức hoặc lối vào phân phối thử nghiệm được ủy quyền; các kênh cụ thể phải tuân theo thông báo chính thức. |

Mã nguồn hỗ trợ hai nền tảng di động. Phiên bản cụ thể của sản phẩm có thể tải xuống phải tuân theo bản ghi phát hành tương ứng. Việc cài đặt iOS yêu cầu trình độ ký và phân phối hiện hành.

1. Tài khoản chuẩn bị **.** Tạo hoặc khôi phục ví trong "My → Wallet → My Wallet" hoặc thêm tài khoản công khai của ví lạnh. Giữ các bản sao lưu cần thiết và thiết lập bảo vệ thiết bị.
2. **Xem danh tính.** Kiểm tra CID, trạng thái danh tính và tài khoản bị ràng buộc trong "Của tôi → Danh tính"; hoạt động kinh doanh yêu cầu tên thật, quyền biểu quyết hoặc danh tính bầu cử được xử lý theo thủ tục của cơ quan đăng ký.
3. **Chọn doanh nghiệp và tài khoản.** Khi bắt đầu chuyển khoản hoặc hoạt động kinh doanh khác, hãy kiểm tra tài khoản thanh toán hoặc chữ ký; tài khoản mặc định và tài khoản giao dịch đơn lẻ có mục đích riêng.
4. Được xem xét và ủy quyền bởi **. Tài khoản cục bộ** sử dụng ủy quyền thiết bị để ký và tài khoản lạnh được CitizenWallet quét và xem xét và kết quả chữ ký sẽ được gửi lại.
5. **Xem kết quả thực tế.** Kiểm tra kết quả xác nhận và thực hiện trên trang giao dịch, đề xuất hoặc doanh nghiệp và tiếp tục truy vấn các mục chưa hoàn thành sau khi mạng được khôi phục.

Việc tạo ví không tự động trao quyền công dân hoặc đủ điều kiện bỏ phiếu; Tính đủ điều kiện thực tế được xác định bởi tính hợp lệ của danh tính, ràng buộc tài khoản, phạm vi bỏ phiếu và các quy tắc đề xuất tương ứng.

<a id="features"></a>

## bạn có thể làm gì

| lối vào hoặc chức năng | Mục đích chính |
|---|---|
| của tôi → danh tính | CID, trạng thái danh tính, tài khoản bị ràng buộc, xác nhận danh tính được hỗ trợ và thay đổi ràng buộc |
| Của tôi → Ví | Ví và tài khoản phái sinh, tài khoản mặc định, địa chỉ mã QR, số dư và hồ sơ |
| Tài sản và giao dịch | Chọn tài khoản thanh toán, điền hoặc scan địa chỉ thanh toán, chuyển khoản và kiểm tra kết quả |
| Nhiều chữ ký cho cá nhân | Xem thành viên và ngưỡng, xử lý các đề xuất được ủy quyền và các vấn đề đồng tài trợ |
| OnChina | Kiểm tra tổ chức và nhiệm kỳ, xem các đề xuất và tham gia quản trị và bỏ phiếu đủ điều kiện |
| hình vuông | Duyệt qua nội dung chiến dịch được đề xuất, theo dõi và chiến dịch, xuất bản hình ảnh, video và bài viết, đồng thời quản lý nội dung nháp và đã xuất bản |
| Trò chuyện và Danh bạ | Quản lý danh bạ, tin nhắn, phương tiện, cuộc gọi và cuộc trò chuyện |
| Của tôi → Thành viên｜Đăng ký | Đăng ký thành viên, người sáng tạo và trạng thái dịch vụ tương ứng |
| Của tôi → Cài đặt | Khóa ứng dụng, phạm vi tin nhắn riêng tư, phạm vi hiển thị trang chủ, danh sách đen, v.v. |

Cổng thông tin liên quan của ngân hàng thanh toán bù trừ xử lý việc ràng buộc, gửi tiền, rút tiền và thay thế theo hoạt động kinh doanh hiện được hỗ trợ. Việc nạp tiền Stablecoin yêu cầu kiểm tra tài sản, mạng, thông tin thanh toán và kết quả thanh toán thực tế; việc xác nhận chữ ký của thông tin nạp tiền và thanh toán thực tế được hoàn thành riêng biệt.

<a id="signing"></a>

## Từ xác nhận của người dùng đến hoàn thành công việc

![Chuẩn bị tài khoản, chọn dịch vụ, xác minh nội dung, ủy quyền cá nhân và xử lý việc sử dụng kết quả truy vấn](workflow.svg)

Hai thiết bị được sử dụng để ký lạnh: CitizenApp bắt đầu hoạt động kinh doanh và hiển thị mã yêu cầu, CitizenWallet đánh giá và ký ngoại tuyến và Ứng dụng quét lại mã phản hồi để tiếp tục gửi và truy vấn. Khóa riêng của người dùng không được chuyển giao cho cơ quan đăng ký hoặc các dịch vụ ngoài chuỗi thông thường.

Phân biệt giao dịch trên chuỗi**Lập, ký, nộp, hoàn thiện và thực hiện kết quả**. Hủy tài khoản dịch vụ,CIDTrạng thái trên chuỗi và tài sản ví được xử lý riêng biệt; khi thay đổi tài khoản bị ràng buộc, việc ủy ​​quyền tài khoản gốc và xác nhận tài khoản đích cũng phải được hoàn thành.

Truyền thông và tiết lộ có phạm vi dữ liệu khác nhau. Trò chuyện sử dụng quy trình mã hóa và thiết bị của mô-đun giao tiếp tương ứng; hình đại diện, nội dung hình vuông, sổ địa chỉ và thông báo được xử lý theo quyền và quy tắc lưu trữ tương ứng. Sao lưu ví và khôi phục lịch sử trò chuyện dựa vào dữ liệu của riêng chúng và không thể thay thế lẫn nhau.

<a id="build"></a>

## Phát triển, xây dựng và cung cấp

Ứng dụng sử dụng Flutter/Dart và được chia thành các không gian làm việc của Dart tùy theo nghiệp vụ; tài khoản, giao dịch, chữ ký, ứng dụng khách nhẹ và khả năng quét mã tiêu thụ CitizenSDK và phần trò chuyện gốc được đặt tại `chat/mls/`.

### Chuẩn bị mã nguồn

Quá trình phát triển gốc sử dụng các thanh toán `citizenchain/` và `citizensdk/` liền kề, cung cấp ngôn ngữ, giao thức và tài nguyên SDK chung tương ứng; phiên bản và tệp khóa phải khớp với mục tiêu phân phối. Tự động hóa chính thức chọn dữ liệu SDK và CitizenChain đã được xác minh theo quy trình của nó.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Trước tiên, hãy chuẩn bị phiên bản đã khai báo của Flutter, Rust, Node.js, Android SDK/NDK hoặc Xcode/CocoaPods, cũng như gói gốc SDK của cùng một phiên bản. Xem mục phụ thuộc [pubspec.yaml](../../../../pubspec.yaml), để lắp ráp công cụ và nền tảng, hãy xem tập lệnh xây dựng [Xây dựng script](../../../../scripts/build.mjs), [Những tuyên bố về sản phẩm](../../../../scripts/config.mjs) và [Quy trình làm việc](../../../../.github/workflows/).

Mục biên dịch cục bộ hiện tại là:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Chọn một nền tảng tại một thời điểm. Mục nhập này hướng đến môi trường công cụ gốc được khai báo trong mã, sử dụng dự án `build/<平台>/` độc lập và không bao gồm các dự án hiện có. Nó xuất ra `TATA_COMPILE` cho việc ký, cài đặt và sử dụng tiếp theo; Trình biên dịch gốc iOS sử dụng các sản phẩm ứng dụng chưa được ký. APK/AAB, IPA chính thức, ký và phát hành cửa hàng được hoàn thiện theo quy trình làm việc tương ứng.

Dự án hoàn chỉnh cũng sẽ được tập hợp với các thông số kỹ thuật chuỗi ban đầu, hình minh họa giấy trắng, tài nguyên ngôn ngữ, tập lệnh trang nạp tiền và thư viện gốc; chỉ thực hiện quá trình biên dịch Flutter không thể chứng minh rằng các tài nguyên phân phối này đã hoàn tất.

### Kiểm tra và nghiệm thu thiết bị

Lối vào kiểm tra sản phẩm là [`lib/test/run.mjs`](../../../../lib/test/run.mjs). Nhóm máy chủ yêu cầu quyền truy cập độc quyền vào thư mục `WORK` tuyệt đối và nhóm thiết bị cũng phải cung cấp rõ ràng các thiết bị biệt lập và các sản phẩm đã được chuẩn bị sẵn. Các nhóm kiểm tra máy chủ, biên dịch, gốc, đầu cuối và hiệu suất được xử lý riêng biệt; thử nghiệm thiết bị không được sử dụng tài sản thực hoặc hoạt động kinh doanh lịch sử không xác định.

<a id="source"></a>

## Điều hướng mã nguồn

| con đường | Trách nhiệm |
|---|---|
| [`lib/`](../../../../lib/) | Khởi chạy ứng dụng, điều hướng, bảo mật và lập lịch kiểm tra |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Trang ví, giao dịch trên chuỗi và quyền truy cập đọc chuỗi |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Hồ sơ người dùng, danh tính, thành viên và cổng thông tin công vụ của tổ chức |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Tương tác đa chữ ký cá nhân với các quỹ tổ chức |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Truyền thông, giao thức mạng và lưu trữ cục bộ |
| [`8964/`](../../../../8964/) | Quảng trường và Sáng tạo |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Xóa tương tác thanh toán và nạp tiền |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Khả năng đầu vào và thiết bị gốc của nền tảng |

## Tài liệu và sản phẩm liên quan

[Mô tả tính năng sản phẩm](../../../../CitizenApp.md) · [Các tài liệu CitizenChain và báo cáo chuyên sâu](https://github.com/crcfrcn/citizenchain) · [Ngoại tuyếnCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

Hoạt động kinh doanh thực tế phụ thuộc vào các khả năng được hỗ trợ bởi chuỗi mục tiêu, máy chủ và phiên bản đã cài đặt. Mã riêng độc lập áp dụng [MIT](../../../../LICENSE) và mã phụ thuộc và mã phái sinh của bên thứ ba giữ lại giấy phép tương ứng của chúng.

---

Bản dịch này là bản dịch máy; các lệnh, đường dẫn và tên giao diện vẫn giữ nguyên và ý nghĩa kỹ thuật tuân theo văn bản gốc tiếng Trung giản thể. [简体中文](../../../../README.md)
