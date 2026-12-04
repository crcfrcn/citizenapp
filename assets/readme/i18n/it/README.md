<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Lingua"> <strong>Italiano</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="../en/README.md" lang="en" hreflang="en">English</a><br>
<a href="../es/README.md" lang="es" hreflang="es">Español</a><br>
<a href="../fr/README.md" lang="fr" hreflang="fr">Français</a><br>
<a href="../de/README.md" lang="de" hreflang="de">Deutsch</a><br>
<a href="../it/README.md" lang="it" hreflang="it">Italiano ✓</a><br>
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

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="Logo CitizenApp"></p>

# CitizenApp · Cittadino

**Gestisci identità e beni, partecipa agli affari pubblici e comunica con i contatti sul tuo telefono cellulare.**

Citizen è un'applicazione di rete per iOS e Android ed è anche il client light node di CitizenChain. Organizza portafogli, identità on-chain, trasferimenti, votazione di proposte, ingressi istituzionali, quadrati e comunicazioni in un unico prodotto, consentendo agli utenti di gestire gli affari in base alle proprie identità e autorizzazioni.

CitizenChain trasporta informazioni su identità, risorse e governance, CitizenSDK fornisce funzionalità di catena e account di base e CitizenServe fornisce servizi off-chain corrispondenti; questa applicazione è responsabile dell'interazione, della conferma dell'utente e della visualizzazione dei risultati.

[Inizia](#start) · [Navigazione delle funzioni](#features) · [Firma e risultato](#signing) · [Sviluppo e costruzione](#build) · [Navigazione del codice sorgente](#source)

Interazione di ![CitizenApp Interazione, SDK, CitizenChain e Divisione Servizio Off-chain](overview.svg)

<a id="start"></a>

## Inizia

| Piattaforma | Ottieni e installa |
|---|---|
| Android | Ottieni l'APK firmato dalla pagina di rilascio ufficiale [Pagina ufficiale di rilascio](https://github.com/crcfrcn/citizenapp/releases) o dai canali aperti del sito Web ufficiale; AAB viene utilizzato per la distribuzione nei negozi |
| iOS | Utilizza il negozio che è stato aperto sul sito ufficiale o l'ingresso autorizzato alla distribuzione di prova; i canali specifici sono soggetti all'annuncio ufficiale. |

Il codice sorgente supporta due piattaforme mobili. La versione specifica del prodotto scaricabile è soggetta al record di rilascio corrispondente. L'installazione di iOS richiede qualifiche di firma e distribuzione applicabili.

1. Conto di preparazione **.** Crea o ripristina un portafoglio in "Il mio → Portafoglio → Il mio portafoglio" o aggiungi un account pubblico del portafoglio freddo. Conserva i backup necessari e configura la protezione del dispositivo.
2. **Visualizza identità.** Controlla CID, stato identità e account vincolato in "Il mio → Identità"; gli affari che richiedono un vero nome, voto o identità elettorale saranno gestiti secondo le procedure dell'ufficio di registrazione.
3. **Seleziona azienda e conto.** Quando disponi un bonifico o altra attività, controlla il conto di pagamento o di firma; il conto predefinito e il conto a transazione singola hanno i propri scopi.
4. Revisionato e autorizzato da **. L'account locale** utilizza l'autorizzazione del dispositivo per firmare e l'account freddo viene scansionato ed esaminato da CitizenWallet e il risultato della firma viene restituito.
5. **Visualizza risultati reali.** Controlla i risultati di conferma ed esecuzione sulla pagina della transazione, della proposta o dell'attività e continua a interrogare gli elementi non completati dopo il ripristino della rete.

La creazione di un portafoglio non conferisce automaticamente la cittadinanza o l’idoneità al voto; l'idoneità effettiva è determinata dalla validità dell'identità, dal vincolo dell'account, dall'ambito di voto e dalle corrispondenti regole della proposta.

<a id="features"></a>

## cosa puoi fare

| ingresso o funzione | Scopo principale |
|---|---|
| la mia → identità | CID, stato dell'identità, account associato, conferma dell'identità supportata e modifica vincolante |
| Il mio → Portafoglio | Portafoglio e conto derivato, conto predefinito, codice QR indirizzo, saldo e registrazioni |
| Beni e transazioni | Seleziona il conto di pagamento, compila o scansiona l'indirizzo di pagamento, trasferisci e controlla i risultati |
| Firme multiple per privati | Visualizza membri e soglie, gestisci proposte autorizzate e questioni di cofinanziamento |
| OnChina | Controlla l'organizzazione e il mandato, visualizza le proposte e partecipa alla governance e al voto idonei |
| quadrato | Sfoglia i contenuti consigliati, seguiti e della campagna, pubblica immagini, video e articoli e gestisci bozze e contenuti pubblicati |
| Chat e contatti | Gestisci contatti, messaggi, contenuti multimediali, chiamate e conversazioni |
| Il mio → Membro｜Iscriviti | Abbonamento membro, creatore e stato del servizio corrispondente |
| Il mio → Impostazioni | Blocco app, intervallo di messaggi privati, intervallo di visibilità della home page, lista nera, ecc. |

Il relativo portale della banca di compensazione gestisce il vincolo, il deposito, il ritiro e la sostituzione in base all'attività attualmente supportata. La ricarica delle stablecoin richiede il controllo degli asset, della rete, delle informazioni di pagamento e dei risultati effettivi dei pagamenti; la conferma della firma delle informazioni di ricarica e il pagamento effettivo vengono completati separatamente.

<a id="signing"></a>

## Dalla conferma dell'utente al completamento dell'attività

![Prepara gli account, seleziona i servizi, verifica i contenuti, autorizza le persone e elabora l'uso dei risultati delle query](workflow.svg)

Per la firma a freddo vengono utilizzati due dispositivi: CitizenApp avvia l'attività e visualizza il codice di richiesta, CitizenWallet esamina e firma offline e l'app esegue la scansione del codice di risposta per continuare a inviare ed eseguire query. Le chiavi private dell'utente non vengono consegnate al registro o ai normali servizi off-chain.

Le transazioni on-chain distinguono **preparazione, firma, invio, conferma finale e risultato dell'esecuzione**. La cancellazione dell'account di servizio, lo stato on-chain CID e le risorse del portafoglio vengono gestiti separatamente; quando si modifica un account associato, è necessario completare anche l'autorizzazione dell'account originale e la conferma dell'account di destinazione.

Le comunicazioni e le informative hanno ambiti di dati diversi. La chat utilizza i processi di crittografia e dispositivo del modulo di comunicazione corrispondente; avatar, contenuti quadrati, rubriche e notifiche vengono trattati secondo le rispettive autorizzazioni e regole di conservazione. Il backup del portafoglio e il ripristino della cronologia chat si basano sui propri dati e non possono sostituirsi a vicenda.

<a id="build"></a>

## Sviluppare, costruire e fornire

L'applicazione utilizza Flutter/Dart ed è suddivisa nell'area di lavoro Dart in base all'attività; account, transazioni, firme, client leggeri e funzionalità di scansione del codice utilizzano CitizenSDK e la parte di chat nativa si trova in `chat/mls/`.

### Preparazione del codice sorgente

Lo sviluppo nativo utilizza i checkout `citizenchain/` e `citizensdk/` adiacenti, che forniscono rispettivamente risorse native per linguaggio, protocollo e SDK condivisi; la versione e i file di blocco devono corrispondere alla consegna di destinazione. L'automazione formale seleziona i dati SDK e CitizenChain verificati in base al processo.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Per prima cosa prepara la versione dichiarata di Flutter, Rust, Node.js, Android SDK/NDK o Xcode/CocoaPods, nonché il pacchetto nativo dell'SDK della stessa versione. Vedere la voce di dipendenza [pubspec.yaml](../../../../pubspec.yaml), per l'assemblaggio dello strumento e della piattaforma vedere [Costruisci lo script](../../../../scripts/build.mjs), dichiarazione del prodotto [Dichiarazioni sul prodotto](../../../../scripts/config.mjs) e flusso di lavoro [Flusso di lavoro](../../../../.github/workflows/).

La voce di compilazione locale corrente è:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Scegli una piattaforma alla volta. Questa voce è orientata all'ambiente dello strumento nativo dichiarato nel codice, utilizzando il progetto indipendente `build/<平台>/`, e non copre i progetti esistenti. Emette `TATA_COMPILE` per la successiva firma, installazione e consumo; La compilazione nativa iOS utilizza prodotti applicativi non firmati. APK/AAB, IPA, firma e rilascio del negozio ufficiali vengono completati in base al flusso di lavoro corrispondente.

Il progetto completo verrà inoltre assemblato con le specifiche della catena originale, illustrazioni di white paper, risorse linguistiche, script di pagine di ricarica e librerie native; la sola esecuzione della compilazione Flutter non può dimostrare che queste risorse di distribuzione siano complete.

### Ispezione e accettazione dell'attrezzatura

L'ingresso per il test del prodotto è [`lib/test/run.mjs`](../../../../lib/test/run.mjs). Il gruppo host richiede l'accesso esclusivo alla directory assoluta `WORK` e il gruppo dispositivi deve anche fornire esplicitamente dispositivi isolati e prodotti preparati. I gruppi di controllo host, compilazione, nativo, end-to-end e prestazioni vengono gestiti separatamente; i test dei dispositivi non dovrebbero utilizzare risorse reali o operazioni commerciali storiche non specificate.

<a id="source"></a>

## Navigazione del codice sorgente

| percorso | Responsabilità |
|---|---|
| [`lib/`](../../../../lib/) | Lancio dell'applicazione, navigazione, sicurezza e pianificazione dei test |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Pagina Wallet, transazioni on-chain e accesso alla lettura a catena |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Profilo utente, identità, membership e portale delle pubbliche relazioni istituzionali |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Interazione personale multifirma con i fondi istituzionali |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Comunicazioni, protocolli di rete e archiviazione locale |
| [`8964/`](../../../../8964/) | Piazza e Creazione |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Cancellazione del pagamento e interazione di ricarica |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Funzionalità di input e dispositivo native della piattaforma |

## Documentazione e prodotti correlati

[Descrizione delle caratteristiche del prodotto](../../../../CitizenApp.md) · [CitizenChain e white paper](https://github.com/crcfrcn/citizenchain) · [Non in lineaCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

L'attività effettiva è soggetta alle funzionalità supportate dalla catena di destinazione, dal server e dalla versione installata. Il codice proprio indipendente adotta [MIT](../../../../LICENSE), mentre i codici dipendenti e derivati ​​di terze parti mantengono le rispettive licenze.

---

Questa traduzione è un traduttore automatico; i comandi, i percorsi e i nomi delle interfacce rimangono gli stessi e il significato tecnico è soggetto al testo originale in cinese semplificato. [简体中文](../../../../README.md)
