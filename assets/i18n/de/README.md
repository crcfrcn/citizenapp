<!-- readme-language-menu:start -->
<div align="right">
<p>
<img src="../../readme/language.svg" width="18" height="18" alt="Sprache"> <a href="../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a> · <a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a> · <a href="../en/README.md" lang="en" hreflang="en">English</a> · <a href="../de/README.md" lang="de" hreflang="de"><strong>Deutsch ✓</strong></a> · <a href="../fr/README.md" lang="fr" hreflang="fr">Français</a> · <a href="../ja/README.md" lang="ja" hreflang="ja">日本語</a> · <a href="../ko/README.md" lang="ko" hreflang="ko">한국어</a> · <a href="../hi/README.md" lang="hi" hreflang="hi">हिन्दी</a> · <a href="../th/README.md" lang="th" hreflang="th">ไทย</a> · <a href="../id/README.md" lang="id" hreflang="id">Bahasa Indonesia</a> · <a href="../ar/README.md" lang="ar" hreflang="ar">العربية</a> · <a href="../es/README.md" lang="es" hreflang="es">Español</a> · <a href="../it/README.md" lang="it" hreflang="it">Italiano</a> · <a href="../pt/README.md" lang="pt" hreflang="pt">Português</a> · <a href="../ru/README.md" lang="ru" hreflang="ru">Русский</a> · <a href="../tr/README.md" lang="tr" hreflang="tr">Türkçe</a> · <a href="../vi/README.md" lang="vi" hreflang="vi">Tiếng Việt</a>
</p>
</div>
<!-- readme-language-menu:end -->

<p align="center"><img src="../../../assets/logo/icon192.png" width="96" alt="CitizenApp-Logo"></p>

# BürgerApp · Bürger

**Verwalten Sie Identität und Vermögenswerte, nehmen Sie an öffentlichen Angelegenheiten teil und kommunizieren Sie mit Kontakten über Ihr Mobiltelefon.**

Citizen ist eine Netzwerkanwendung für iOS und Android und außerdem der Light Node-Client von CitizenChain. Es organisiert Wallets, On-Chain-Identitäten, Transfers, Vorschlagsabstimmungen, institutionelle Eingänge, Plätze und Kommunikation in einem Produkt und ermöglicht es Benutzern, Geschäfte gemäß ihren eigenen Identitäten und Berechtigungen abzuwickeln.

CitizenChain trägt Identitäts-, Vermögens- und Governance-Fakten, CitizenSDK bietet grundlegende Ketten- und Kontofunktionen und CitizenServe stellt entsprechende Off-Chain-Dienste bereit; Diese Anwendung ist für die Interaktion, Benutzerbestätigung und Ergebnisanzeige verantwortlich.

[Fangen Sie an](#start) · [Funktionsnavigation](#features) · [Unterschrift und Ergebnis](#signing) · [Entwicklung und Bau](#build) · [Quellcode-Navigation](#source)

Interaktion zwischen ![CitizenApp Interaktion, SDK, CitizenChain und Off-Chain-Serviceabteilung](overview.svg)

<a id="start"></a>

## Fangen Sie an

| Plattform | Besorgen und installieren |
|---|---|
| Android | Besorgen Sie sich die signierte APK von der offiziellen Veröffentlichungsseite [Offizielle Veröffentlichungsseite](https://github.com/crcfrcn/citizenapp/releases) oder über die offenen Kanäle der offiziellen Website. AAB wird für den Filialvertrieb verwendet |
| iOS | Nutzen Sie den Store, der auf der offiziellen Website eröffnet wurde, oder den autorisierten Testvertriebseingang; Die spezifischen Kanäle unterliegen der offiziellen Ankündigung. |

Der Quellcode unterstützt zwei mobile Plattformen. Die spezifische Version des herunterladbaren Produkts unterliegt dem entsprechenden Release-Datensatz. Für die iOS-Installation sind entsprechende Signatur- und Vertriebsqualifikationen erforderlich.

1. **Vorbereitungskonto.** Erstellen oder stellen Sie ein Wallet unter „Mein → Wallet → Mein Wallet“ wieder her oder fügen Sie ein öffentliches Konto des Cold Wallets hinzu. Bewahren Sie die erforderlichen Backups auf und richten Sie den Geräteschutz ein.
2. **Identität anzeigen.** Überprüfen Sie CID, den Identitätsstatus und das gebundene Konto unter „Meine → Identität“. Geschäfte, die einen echten Namen, eine Stimm- oder Wahlidentität erfordern, werden gemäß den Verfahren des Registrierungsbüros abgewickelt.
3. **Wählen Sie Unternehmen und Konto aus.** Überprüfen Sie bei der Einleitung einer Überweisung oder eines anderen Geschäfts das Zahlungs- oder Signaturkonto; Das Standardkonto und das Einzeltransaktionskonto haben ihre eigenen Zwecke.
4. Geprüft und autorisiert von **. Das lokale Konto** verwendet die Geräteautorisierung zum Signieren, und das Kaltkonto wird von CitizenWallet gescannt und überprüft und das Signaturergebnis wird zurückgesendet.
5. **Reale Ergebnisse anzeigen.** Überprüfen Sie die Bestätigungs- und Ausführungsergebnisse auf der Transaktions-, Angebots- oder Geschäftsseite und fragen Sie nach der Wiederherstellung des Netzwerks weiterhin unfertige Elemente ab.

Das Erstellen einer Wallet verleiht nicht automatisch die Staatsbürgerschaft oder das Wahlrecht; Die tatsächliche Berechtigung wird durch die Identitätsgültigkeit, die Kontobindung, den Abstimmungsumfang und die entsprechenden Vorschlagsregeln bestimmt.

<a id="features"></a>

## was du tun kannst

| Eingang oder Funktion | Hauptzweck |
|---|---|
| meine → Identität | CID, Identitätsstatus, gebundenes Konto, unterstützte Identitätsbestätigung und Bindungsänderung |
| Mein → Portemonnaie | Wallet und abgeleitetes Konto, Standardkonto, Adress-QR-Code, Kontostand und Aufzeichnungen |
| Vermögenswerte und Transaktionen | Zahlungskonto auswählen, Zahlungsadresse eingeben oder scannen, übertragen und Ergebnisse prüfen |
| Mehrfachsignaturen für Einzelpersonen | Sehen Sie sich Mitglieder und Schwellenwerte an, bearbeiten Sie genehmigte Vorschläge und Kofinanzierungsangelegenheiten |
| OnChina | Überprüfen Sie die Organisation und Amtszeit, sehen Sie sich Vorschläge an und beteiligen Sie sich an der wahlberechtigten Verwaltung und Abstimmung |
| quadratisch | Durchsuchen Sie empfohlene, verfolgte und Kampagneninhalte, veröffentlichen Sie Bilder, Videos und Artikel und verwalten Sie Entwürfe und veröffentlichte Inhalte |
| Chat und Kontakte | Verwalten Sie Kontakte, Nachrichten, Medien, Anrufe und Gespräche |
| Mein → Mitglied｜Abonnieren | Mitglied, Ersteller-Abonnement und entsprechender Servicestatus |
| Meine → Einstellungen | App-Sperre, privater Nachrichtenbereich, Sichtbarkeitsbereich der Startseite, Blacklist usw. |

Die Einstellungen für die Clearingbank sind derzeit nicht verfügbar. Das Aufladen von Stablecoins erfordert die Überprüfung von Vermögenswerten, Netzwerk, Zahlungsinformationen und tatsächlichen Zahlungsergebnissen. Die Bestätigung der Unterschrift der Aufladeinformationen und die tatsächliche Zahlung erfolgen separat.

<a id="signing"></a>

## Von der Benutzerbestätigung bis zum Geschäftsabschluss

![Konten vorbereiten, Dienste auswählen, Inhalte verifizieren, Einzelpersonen autorisieren und die Verwendung von Abfrageergebnissen verarbeiten](workflow.svg)

Für die Kaltsignierung werden zwei Geräte verwendet: CitizenApp initiiert den Geschäftsvorgang und zeigt den Anforderungscode an, CitizenWallet überprüft und signiert offline und die App scannt den Antwortcode zurück, um mit der Übermittlung und Abfrage fortzufahren. Private Schlüssel des Benutzers werden nicht an die Registrierungsstelle oder normale Off-Chain-Dienste übergeben.

On-Chain-Transaktionen unterscheiden **Vorbereitung, Signatur, Übermittlung, endgültige Bestätigung und Ausführungsergebnis**. Die Kündigung des Dienstkontos, der On-Chain-Status CID und die Wallet-Vermögenswerte werden separat behandelt. Beim Ändern eines gebundenen Kontos müssen auch die Autorisierung des Originalkontos und die Bestätigung des Zielkontos abgeschlossen werden.

Mitteilungen und Offenlegungen haben unterschiedliche Datenumfänge. Chat nutzt die Verschlüsselungs- und Geräteprozesse des entsprechenden Kommunikationsmoduls; Avatare, Square-Inhalte, Adressbücher und Benachrichtigungen werden gemäß ihren jeweiligen Berechtigungen und Speicherregeln verarbeitet. Die Sicherung des Wallets und die Wiederherstellung des Chatverlaufs basieren auf jeweils eigenen Daten und können sich nicht gegenseitig ersetzen.

<a id="build"></a>

## Entwickeln, bauen und liefern

Die Anwendung verwendet Flutter/Dart und ist je nach Geschäft in Dart-Arbeitsbereiche unterteilt; Konten, Transaktionen, Signaturen, Light Clients und Code-Scan-Funktionen verbrauchen CitizenSDK, und der native Chat-Teil befindet sich unter `chat/mls/`.

### Vorbereitung des Quellcodes

Die native Entwicklung verwendet benachbarte Checkouts `citizenchain/` und `citizensdk/`, die gemeinsame native Sprach-, Protokoll- und SDK-Ressourcen bereitstellen. Version und Sperrdateien müssen mit der Zielauslieferung übereinstimmen. Die formale Automatisierung wählt die verifizierten SDK- und CitizenChain-Daten entsprechend ihrem Prozess aus.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Bereiten Sie zunächst die deklarierte Version von Flutter, Rust, Node.js, Android SDK/NDK oder Xcode/CocoaPods sowie das native SDK-Paket derselben Version vor. Siehe Abhängigkeitseintrag [pubspec.yaml](../../../pubspec.yaml), für Tool- und Plattformassembly siehe [Erstellen Sie das Skript](../../../scripts/build.mjs), [Produktansprüche](../../../scripts/config.mjs) und [Arbeitsablauf](../../../.github/workflows/).

Der aktuelle lokale Kompilierungseintrag lautet:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Wählen Sie jeweils eine Plattform aus. Dieser Eintrag orientiert sich an der im Code deklarierten nativen Tool-Umgebung unter Verwendung des unabhängigen `build/<平台>/`-Projekts und deckt keine bestehenden Projekte ab. Es gibt `TATA_COMPILE` zur späteren Signierung, Installation und Nutzung aus; Die native iOS-Kompilierung verwendet nicht signierte Anwendungsprodukte. Offizielle APK/AAB, IPA, Store-Signierung und Freigabe werden gemäß dem entsprechenden Workflow durchgeführt.

Das komplette Projekt wird außerdem mit den ursprünglichen Kettenspezifikationen, Whitepaper-Illustrationen, Sprachressourcen, Aufladeseiten-Skripten und nativen Bibliotheken zusammengestellt; Die Ausführung der Flutter-Kompilierung allein kann nicht beweisen, dass diese Bereitstellungsressourcen vollständig sind.

### Inspektion und Geräteabnahme

Der Produkttesteingang lautet [`lib/test/run.mjs`](../../../lib/test/run.mjs). Die Hostgruppe benötigt exklusiven Zugriff auf das absolute `WORK`-Verzeichnis und die Gerätegruppe muss außerdem explizit isolierte Geräte und vorbereitete Produkte bereitstellen. Hostprüfung, Kompilierung, native, End-to-End- und Leistungsgruppen werden separat behandelt; Bei Gerätetests dürfen keine realen Vermögenswerte oder nicht näher bezeichneten historischen Geschäftsabläufe zum Einsatz kommen.

<a id="source"></a>

## Quellcode-Navigation

| Pfad | Verantwortlichkeiten |
|---|---|
| [`lib/`](../../../lib/) | Anwendungsstart, Navigation, Sicherheit und Testplanung |
| [`wallet/`](../../../wallet/)、[`chain/`](../../../chain/) | Wallet, On-Chain-Transaktionen, Off-Chain-Abwicklung und Lesen von Blockchain-Daten |
| [`user/`](../../../user/)、[`citizen/`](../../../citizen/) | Benutzerprofile, Identität, Sitzungen und öffentliche Angelegenheiten von Institutionen |
| [`membership/`](../../../membership/) | Mitgliedschaft, Creator-Abonnements und Nutzungsbelege |
| [`personal/`](../../../personal/)、[`multisig/`](../../../multisig/) | Persönliche Multi-Signatur-Interaktion mit institutionellen Fonds |
| [`system/`](../../../system/) | CitizenSDK-Anbindung, gemeinsames HTTPS, Anfrageauthentifizierung und Sitzungstypen |
| [`chat/`](../../../chat/) | Chats, Nachrichten und Medienübertragung · [Chatprotokoll](https://github.com/crcfrcn/citizenserve/tree/main/chat/proto) |
| [`storage/`](../../../storage/) | Lokale Speicherung |
| [`8964/`](../../../8964/) | Quadrat und Schöpfung |
| [`topup/`](../../../topup/) | Aufladen mit Stablecoins |
| [`android/`](../../../android/)、[`ios/`](../../../ios/) | Plattformnative Eingabe- und Gerätefunktionen |

## Dokumentation und verwandte Produkte

[Produktbeschreibung](../../../CitizenApp.md) · [CitizenChain und Weißbücher](https://github.com/crcfrcn/citizenchain) · [OfflineCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

Das eigentliche Geschäft unterliegt den Fähigkeiten, die von der Zielkette, dem Server und der installierten Version unterstützt werden. Der unabhängige eigene Code übernimmt [MIT](../../../LICENSE), und abhängige und abgeleitete Codes von Drittanbietern behalten ihre jeweiligen Lizenzen.

---

Bei dieser Übersetzung handelt es sich um eine maschinelle Übersetzung; Die Befehle, Pfade und Schnittstellennamen bleiben gleich und die technische Bedeutung unterliegt dem ursprünglichen Text in vereinfachtem Chinesisch. [简体中文](../../../README.md)
