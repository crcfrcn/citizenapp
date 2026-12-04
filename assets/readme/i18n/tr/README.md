<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Dil"> <strong>Türkçe</strong></summary>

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
<a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a><br>
<a href="../th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe ✓</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="CitizenApp Logosu"></p>

# VatandaşUygulaması · Vatandaş

**Kimlik ve varlıkları yönetin, kamu işlerine katılın ve cep telefonunuzdaki kişilerle iletişim kurun.**

Citizen, iOS ve Android için ağ bağlantılı bir uygulamadır ve aynı zamanda CitizenChain için hafif bir düğüm istemcisi olarak hizmet verir. Cüzdanları, zincir içi kimlikleri, transferleri, teklif oylaması, kurumsal girişleri, plazaları ve iletişim organizasyonlarını tek bir üründe entegre ederek kullanıcıların kendi kimlikleri ve yetkilerine göre iş yapmalarını sağlar.

CitizenChain kimlik, varlıklar ve yönetişim bilgilerini taşır, CitizenSDK temel zincir içi ve hesap yetenekleri sunar CitizenServe buna karşılık gelen zincir dışı hizmetleri sunar; Bu uygulama, etkileşim, kullanıcı onayı ve sonuç gösteriminden sorumludur.

[Başlayın](#start)'ye Başlarken · [Fonksiyon navigasyonu](#features) · [İmza ve sonuç](#signing) · [Gelişim ve İnşaat](#build) · [Kaynak kodu navigasyonu](#source)

![CitizenApp Etkileşim, SDK, CitizenChain ve Zincir Dışı Hizmet Bölümü](overview.svg)

<a id="start"></a>

## Başlayın

| Platform | Edinim ve kurulum |
|---|---|
| Android | İmzalı APK'yı [Resmi yayın sayfası](https://github.com/crcfrcn/citizenapp/releases)'den veya resmi web sitesinin açık kanallarından edinin; AAB mağaza dağıtımı için kullanılır |
| iOS | Resmi internet sitesinde açılmış olan mağazayı veya yetkili test dağıtım girişini kullanın; Belirli kanallar resmi duyuruya tabidir. |

Kaynak kodu her iki mobil platformu da destekler ve indirilebilir sürüm ilgili sürüm kayıtlarına tabidir. iOS kurulumu için geçerli imza ve dağıtım nitelikleri gereklidir.

1. **hazırlık hesabı.** "My → Wallet → My Wallet" bölümünde bir cüzdan oluşturun veya geri yükleyin ya da soğuk cüzdanın genel hesabını ekleyin. Gerekli yedeklemeleri saklayın ve cihaz korumasını ayarlayın.
2. **Kimliği görüntüle.** "My → Identity" bölümünde CID'yi, kimlik durumunu ve bağlı hesabı kontrol edin; Gerçek isim, oy verme veya seçim kimliği gerektiren işler, kayıt bürosunun prosedürlerine göre ele alınacaktır.
3. **İşletmeyi ve hesabı seçin.** Bir transfer veya başka bir iş başlatırken ödeme veya imza hesabını kontrol edin; varsayılan hesap ve tek işlem hesabının kendi amaçları vardır.
4. **tarafından incelendi ve yetkilendirildi. Yerel hesap** imzalamak için cihaz yetkilendirmesini kullanır ve soğuk hesap CitizenWallet tarafından taranıp incelenir ve imza sonucu geri gönderilir.
5. **Gerçek sonuçları görüntüleyin.** İşlem, teklif veya iş sayfasındaki onay ve yürütme sonuçlarını kontrol edin ve ağ geri yüklendikten sonra tamamlanmamış öğeleri sorgulamaya devam edin.

Cüzdan oluşturmak otomatik olarak vatandaşlık veya oy hakkı vermez; Gerçek uygunluk, kimlik geçerliliği, hesap bağlama, oy kullanma kapsamı ve ilgili teklif kuralları ile belirlenir.

<a id="features"></a>

## ne yapabilirsin

| Giriş veya işlev | Ana amaç |
|---|---|
| Benim → kimliğim | CID. Kimlik durumu, bağlı hesaplar, desteklenen kimlik doğrulama ve yeniden bağlama |
| Benim → cüzdanım | Cüzdanlar ve türetilmiş hesaplar, varsayılan hesaplar, adres QR kodları, bakiyeler ve kayıtlar |
| Varlıklar ve ticaret | Ödeme hesabını seçin, ödeme adresini doldurun veya tarayın ve sonuçlarını sorgulayın |
| Bireyler için çoklu imza | Üyeleri ve eşikleri gözden geçirin, yetkili teklifleri ve ortak finansman konularını ele alın |
| OnChina | Kurumları ve atamaları kontrol edin, teklifleri inceleyin, nitelikli yönetişim ve oy kullanmaya katılın |
| Meydan | Önerileri, takipleri ve kampanya içeriklerini inceleyin, görseller, videolar ve makaleler yayınlayın, taslakları ve yayınlanan içerikleri yönetin |
| Sohbet ve kişiler | Kişileri, mesajları, medyayı, aramaları ve oturumları yönetin |
| Benim → Üyem | Abonelik | Üye, yaratıcı aboneliği ve ilgili hizmet durumu |
| → ayarlarım | Uygulama kilitleri, özel mesaj kapsamları, ana sayfa görünürlüğü ve kara listeler gibi birçok konu |

Banka ile ilgili takas giriş noktaları, mevcut desteklenen iş koşullarına göre bağlama, yatırma, çekme ve değiştirme işlemlerini gerçekleştirir. Stabilcoin mevduatları varlıkları, ağları, ödeme bilgilerini ve gerçek ödeme sonuçlarını doğrulamalıdır; Yükleme bilgilerinin imzasının ve gerçek ödemenin ayrı ayrı tamamlandığını doğrulayın.

<a id="signing"></a>

## Kullanıcı onayından işin tamamlanmasına kadar

![Hesapları hazırlayın, hizmetleri seçin, içeriği doğrulayın, bireyleri yetkileyin ve sorgu sonuçlarının kullanımını işleyin](workflow.svg)

Soğuk imzalar iki cihaz kullanır: CitizenApp işi başlatır ve istek kodunu görüntüler, çevrimdışı inceleme ve imzalamayı CitizenWallet ve uygulama yanıt kodunu tararak göndermeye ve sorgulamaya devam eder. Kullanıcı özel anahtarları kayıt kuruluşlarına veya normal zincir dışı servislere teslim edilmez.

Zincir içi işlemler, hazırlık, imzalama, gönderim, nihai onay ve yürütme sonuçları **** içerir. Hizmet hesabı iptali, CID zincir içi durum ve cüzdan varlıklarının ayrı ayrı yönetilmesi; Bağlı hesabı değiştirmek ayrıca orijinal hesabın yetkilendirilmesini ve hedef hesabın onaylanmasını gerektirir.

İletişim ve kamuya açık içerik farklı veri kapsamlarına sahiptir. İletişim modülleri kullanılarak sohbetlerin şifreleme ve cihaz süreçleri; Avatarlar, plaza içeriği, kişiler ve bildirimler, ilgili izinleri ve depolama kurallarına göre yönetilir. Cüzdan yedeği ve sohbet geçmişi kurtarma, ilgili verilere bağlıdır ve birbirini değiştiremez.

<a id="build"></a>

## Geliştirme, inşa etme ve teslim etme

Uygulamalar, iş bazında Dart çalışma alanlarına ayrılmış Flutter / Dart kullanır; Hesap, işlemler, imzalar, hafif istemci ve QR kod tarama özellikleri CitizenSDK'yı tüketirken, yerel sohbet bölümü `chat/mls/`'de yer alır.

### Kaynak kodu hazırlama

Yerel geliştirme, bitişik `citizenchain/` ve `citizensdk/` checkout'ları kullanır; sırasıyla paylaşılan diller, protokoller ve yerel SDK kaynakları sağlar; Sürümler ve kilit dosyaları hedef teslimatla eşleşmelidir. Resmi otomasyon, sürecine göre doğrulanmış SDK'ları ve CitizenChain malzemeleri seçer.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Öncelikle, Flutter, Rust, Node.js, Android SDK/NDK veya Xcode/CocoaPods'un beyan edilmiş sürümlerini ve aynı sürümün yerel SDK paketini hazırlayın. Bağımlılık giriş noktaları [pubspec.yaml](../../../../pubspec.yaml) içinde bulunur; araçlar ve platform montajı [Scripti derleyin](../../../../scripts/build.mjs), [Ürün iddiaları](../../../../scripts/config.mjs) ve [İş akışı](../../../../.github/workflows/)'da bulunur.

Mevcut yerel derleme girişi şudur:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Her seferinde bir platform seçin. Bu girdi, kodda tanımlanan yerel araç ortamı için, bağımsız `build/<平台>/` projeleri kullanılarak ve mevcut projeler tarafından geçersiz kılınmayan ortam için tasarlanmıştır. Sonraki imzalar, kurulumlar ve tüketim için `TATA_COMPILE` çıkarır; iOS yerel derlemesi, imzasız uygulama artefaktları kullanır. Resmi APK/AAB, IPA, mağaza imzaları ve yayınları ilgili iş akışlarına göre tamamlanır.

Tam projeler ayrıca orijinal montaj zinciri spesifikasyonları, beyaz kağıt çizimleri, dil kaynakları, şarj sayfası betikleri ve yerel kütüphaneleri içerecektir; Flutter derlemesini tek başına gerçekleştirmek, bu teslimat kaynaklarının eksiksizliğini kanıtlamaz.

### Denetim ve ekipman kabulü

Ürün test girişi [`lib/test/run.mjs`](../../../../lib/test/run.mjs)'dir. Ana bilgisayar grubu, mutlak `WORK` dizinine özel erişim gerektirir ve aygıt grubunun ayrıca açıkça yalıtılmış aygıtlar ve hazırlanmış ürünler sağlaması gerekir. Ana bilgisayar kontrolü, derleme, yerel, uçtan uca ve performans grupları ayrı ayrı ele alınır; Cihaz testinde gerçek varlıklar veya belirtilmemiş geçmiş iş operasyonları kullanılmamalıdır.

<a id="source"></a>

## Kaynak kodu navigasyonu

| Yol | Sorumluluklar |
|---|---|
| [`lib/`](../../../../lib/) | Uygulama başlatma, gezinme, güvenlik ve test zamanlaması |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Cüzdan sayfası, zincir içi işlemler ve zincir içi okuma erişimi |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Kullanıcı profilleri, kimlikleri, üye ve kurumsal halkla ilişkiler portalları |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Kurumsal fonlarla kişisel çoklu imza etkileşimi |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | İletişim, ağ protokolleri ve yerel depolama |
| [`8964/`](../../../../8964/) | Meydan ve yaratılış |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Ödeme ve yükleme etkileşiminin tasfiyesi |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Platformun yerel girdi ve cihaz yetenekleri |

## Dokümantasyon ve ilgili ürünler

[Ürün özellik açıklaması](../../../../CitizenApp.md) · [CitizenChain ve beyaz kitaplar](https://github.com/crcfrcn/citizenchain) · [Çevrimdışı CitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

Gerçek iş, hedef zincir, sunucu ve kurulu sürümün desteklediği yeteneklere bağlıdır. Bağımsız özel kod [MIT](../../../../LICENSE); üçüncü taraf bağımlılıklar ve türev kodlar kendi lisanslarını korur.

---

Bu çeviri makine çevirisi; Komutlar, yollar ve arayüz adları değişmeden kalır ve teknik anlamları Çince Basitleştirilmiş orijinaline dayanır. [简体中文](../../../../README.md)
