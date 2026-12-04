<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Bahasa"> <strong>Bahasa Indonesia</strong></summary>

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
<a href="../id/README.md" lang="id" hreflang="id">Bahasa Indonesia ✓</a><br>
<a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a><br>
<a href="../th/README.md" lang="th" hreflang="th">ไทย</a><br>
<a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe</a><br>
</p>
</details>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="Logo CitizenApp"></p>

# CitizenApp · Warga Negara

**Kelola identitas dan aset, berpartisipasi dalam urusan publik, dan berkomunikasi dengan kontak di ponsel Anda.**

Citizen adalah aplikasi jaringan untuk iOS dan Android, dan juga merupakan klien light node dari CitizenChain. Ini mengatur dompet, identitas on-chain, transfer, pemungutan suara proposal, pintu masuk institusi, kotak dan komunikasi ke dalam satu produk, memungkinkan pengguna untuk menangani bisnis sesuai dengan identitas dan otorisasi mereka sendiri.

CitizenChain membawa identitas, aset, dan fakta tata kelola, CitizenSDK menyediakan kemampuan dasar rantai dan akun, dan CitizenServe menyediakan layanan off-chain yang sesuai; aplikasi ini bertanggung jawab atas interaksi, konfirmasi pengguna, dan tampilan hasil.

[Mulailah](#start) · [Navigasi fungsi](#features) · [Tanda tangan dan hasil](#signing) · [Pengembangan dan Konstruksi](#build) · [Navigasi kode sumber](#source)

Interaksi ![CitizenApp Divisi Interaksi, SDK, CitizenChain, dan Layanan Off-chain](overview.svg)

<a id="start"></a>

## Mulailah

| Peron | Dapatkan dan instal |
|---|---|
| Android | Dapatkan APK yang ditandatangani dari halaman rilis resmi [Halaman rilis resmi](https://github.com/crcfrcn/citizenapp/releases) atau saluran terbuka situs web resmi; AAB digunakan untuk distribusi toko |
| iOS | Menggunakan toko yang telah dibuka pada situs resmi atau pintu masuk distribusi tes resmi; saluran tertentu tunduk pada pengumuman resmi. |

Kode sumber mendukung dua platform seluler. Versi spesifik dari produk yang dapat diunduh tunduk pada catatan rilis yang sesuai. Instalasi iOS memerlukan kualifikasi penandatanganan dan distribusi yang berlaku.

1. Akun persiapan **.** Buat atau pulihkan dompet di "Saya → Dompet → Dompet Saya", atau tambahkan akun publik dari dompet dingin. Simpan cadangan yang diperlukan dan atur perlindungan perangkat.
2. **Lihat identitas.** Periksa CID, status identitas dan akun terikat di "Saya → Identitas"; bisnis yang memerlukan nama asli, pemungutan suara atau identitas pemilihan harus ditangani sesuai dengan prosedur biro pendaftaran.
3. **Pilih bisnis dan akun.** Saat memulai transfer atau bisnis lainnya, periksa rekening pembayaran atau tanda tangan; akun default dan akun transaksi tunggal memiliki tujuannya masing-masing.
4. Ditinjau dan disahkan oleh **. Akun lokal** menggunakan otorisasi perangkat untuk menandatangani, dan akun dingin dipindai dan ditinjau oleh CitizenWallet dan hasil tanda tangan dikirim kembali.
5. **Lihat hasil nyata.** Periksa hasil konfirmasi dan eksekusi pada halaman transaksi, proposal atau bisnis, dan lanjutkan menanyakan item yang belum selesai setelah jaringan dipulihkan.

Membuat dompet tidak secara otomatis memberikan kewarganegaraan atau kelayakan untuk memilih; kelayakan sebenarnya ditentukan oleh validitas identitas, pengikatan akun, cakupan pemungutan suara, dan aturan proposal terkait.

<a id="features"></a>

## apa yang bisa kamu lakukan

| pintu masuk atau fungsi | Tujuan utama |
|---|---|
| saya → identitas | CID, status identitas, akun terikat, konfirmasi identitas yang didukung, dan perubahan yang mengikat |
| Saya → Dompet | Dompet dan akun turunan, akun default, alamat kode QR, saldo dan catatan |
| Aset dan Transaksi | Pilih rekening pembayaran, isi atau pindai alamat pembayaran, transfer dan periksa hasilnya |
| Banyak tanda tangan untuk individu | Lihat anggota dan ambang batas, tangani proposal resmi dan masalah pendanaan bersama |
| OnChina | Periksa organisasi dan masa jabatan, lihat proposal, dan berpartisipasi dalam tata kelola dan pemungutan suara yang memenuhi syarat |
| persegi | Jelajahi konten yang direkomendasikan, diikuti, dan kampanye, publikasikan gambar, video, dan artikel, serta kelola konten draf dan publikasi |
| Obrolan dan Kontak | Kelola kontak, pesan, media, panggilan, dan percakapan |
| Saya → Anggota｜Berlangganan | Anggota, langganan pembuat, dan status layanan terkait |
| Saya → Pengaturan | Kunci aplikasi, rentang pesan pribadi, rentang visibilitas halaman beranda, daftar hitam, dll. |

Portal bank kliring yang relevan menangani pengikatan, penyetoran, penarikan, dan penggantian sesuai dengan bisnis yang didukung saat ini. Pengisian ulang Stablecoin memerlukan pemeriksaan aset, jaringan, informasi pembayaran, dan hasil pembayaran aktual; mengonfirmasi tanda tangan informasi isi ulang dan pembayaran aktual diselesaikan secara terpisah.

<a id="signing"></a>

## Dari konfirmasi pengguna hingga penyelesaian bisnis

![Siapkan akun, pilih layanan, verifikasi konten, otorisasi individu, dan proses penggunaan hasil kueri](workflow.svg)

Dua perangkat digunakan untuk penandatanganan dingin: CitizenApp memulai bisnis dan menampilkan kode permintaan, CitizenWallet meninjau dan menandatangani secara offline, dan Aplikasi memindai kembali kode respons untuk melanjutkan pengiriman dan pembuatan kueri. Kunci pribadi pengguna tidak diserahkan ke registri atau layanan off-chain biasa.

Transaksi on-chain membedakan persiapan **, tanda tangan, penyerahan, konfirmasi akhir, dan hasil eksekusi**. Pembatalan akun layanan, status on-chain CID, dan aset dompet ditangani secara terpisah; saat mengubah akun terikat, otorisasi akun asli dan konfirmasi akun target juga harus diselesaikan.

Komunikasi dan pengungkapan memiliki cakupan data yang berbeda. Obrolan menggunakan proses enkripsi dan perangkat dari modul komunikasi yang sesuai; avatar, konten persegi, buku alamat, dan notifikasi diproses sesuai dengan izin dan aturan penyimpanannya masing-masing. Pencadangan dompet dan pemulihan riwayat obrolan mengandalkan datanya sendiri dan tidak dapat saling menggantikan.

<a id="build"></a>

## Mengembangkan, membangun, dan menyampaikan

Aplikasi menggunakan Flutter / Dart dan dibagi menjadi ruang kerja Dart menurut bisnis; akun, transaksi, tanda tangan, klien ringan, dan kemampuan pemindaian kode menggunakan CitizenSDK, dan bagian obrolan asli terletak di `chat/mls/`.

### Persiapan kode sumber

Pengembangan asli menggunakan checkout `citizenchain/` dan `citizensdk/` yang berdekatan, yang masing-masing menyediakan bahasa, protokol, dan sumber daya asli SDK bersama; versi dan file kunci harus sesuai dengan target pengiriman. Otomatisasi formal memilih data SDK dan CitizenChain yang terverifikasi sesuai dengan prosesnya.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Pertama siapkan versi Flutter, Rust, Node.js, Android SDK/NDK atau Xcode/CocoaPods yang dideklarasikan, serta paket asli SDK dari versi yang sama. Lihat entri ketergantungan [pubspec.yaml](../../../../pubspec.yaml), untuk perakitan alat dan platform, lihat skrip build [Bangun skrip](../../../../scripts/build.mjs), deklarasi produk [Klaim produk](../../../../scripts/config.mjs) dan alur kerja [Alur Kerja](../../../../.github/workflows/).

Entri kompilasi lokal saat ini adalah:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Pilih satu platform pada satu waktu. Entri ini berorientasi pada lingkungan alat asli yang dideklarasikan dalam kode, menggunakan proyek independen `build/<平台>/`, dan tidak mencakup proyek yang sudah ada. Ini menghasilkan `TATA_COMPILE` untuk penandatanganan, instalasi, dan konsumsi selanjutnya; Kompilasi asli iOS menggunakan produk aplikasi yang tidak ditandatangani. APK/AAB resmi, IPA, penandatanganan dan rilis toko diselesaikan sesuai dengan alur kerja yang sesuai.

Proyek lengkap juga akan dirakit dengan spesifikasi rantai asli, ilustrasi kertas putih, sumber daya bahasa, skrip halaman isi ulang, dan perpustakaan asli; mengeksekusi kompilasi Flutter saja tidak dapat membuktikan bahwa sumber daya pengiriman ini sudah lengkap.

### Inspeksi dan penerimaan peralatan

Pintu masuk pengujian produk adalah [`lib/test/run.mjs`](../../../../lib/test/run.mjs). Grup host memerlukan akses eksklusif ke direktori absolut `WORK`, dan grup perangkat juga harus secara eksplisit menyediakan perangkat terisolasi dan produk siap pakai. Pemeriksaan host, kompilasi, grup asli, ujung ke ujung, dan kinerja ditangani secara terpisah; pengujian perangkat tidak boleh menggunakan aset nyata atau riwayat operasi bisnis yang tidak ditentukan.

<a id="source"></a>

## Navigasi kode sumber

| jalan | Tanggung jawab |
|---|---|
| [`lib/`](../../../../lib/) | Peluncuran aplikasi, navigasi, keamanan dan penjadwalan pengujian |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Halaman dompet, transaksi on-chain dan akses membaca berantai |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Profil pengguna, identitas, keanggotaan dan portal urusan masyarakat institusi |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Interaksi multi-tanda tangan pribadi dengan dana institusi |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Komunikasi, protokol jaringan dan penyimpanan lokal |
| [`8964/`](../../../../8964/) | Persegi dan Penciptaan |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Kliring pembayaran dan interaksi isi ulang |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Input asli platform dan kemampuan perangkat |

## Dokumentasi dan produk terkait

[Deskripsi fitur produk](../../../../CitizenApp.md) · [CitizenChain dan makalah putih](https://github.com/crcfrcn/citizenchain) · [OfflineCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

Bisnis sebenarnya bergantung pada kemampuan yang didukung oleh rantai target, server, dan versi yang diinstal. Kode independen milik sendiri mengadopsi [MIT](../../../../LICENSE), dan kode dependen dan turunan pihak ketiga tetap mempertahankan lisensinya masing-masing.

---

Terjemahan ini adalah terjemahan mesin; perintah, jalur, dan nama antarmuka tetap sama, dan arti teknisnya tunduk pada teks asli Mandarin Sederhana. [简体中文](../../../../README.md)
