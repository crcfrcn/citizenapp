<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Langue"> <strong>Français</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="../en/README.md" lang="en" hreflang="en">English</a><br>
<a href="../es/README.md" lang="es" hreflang="es">Español</a><br>
<a href="../fr/README.md" lang="fr" hreflang="fr">Français ✓</a><br>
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

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="Logo CitizenApp"></p>

# CitizenApp · Citoyen

**Gérez votre identité et vos actifs, participez aux affaires publiques et communiquez avec vos contacts sur votre téléphone mobile.**

Citizen est une application réseau pour iOS et Android, et est également le client de nœud léger de CitizenChain. Il organise les portefeuilles, les identités en chaîne, les transferts, le vote de propositions, les entrées institutionnelles, les places et les communications en un seul produit, permettant aux utilisateurs de gérer leurs affaires en fonction de leurs propres identités et autorisations.

CitizenChain contient des informations sur l'identité, les actifs et la gouvernance, CitizenSDK fournit des fonctionnalités de base en matière de chaîne et de compte, et CitizenServe fournit les services hors chaîne correspondants ; cette application est responsable de l'interaction, de la confirmation de l'utilisateur et de l'affichage des résultats.

[Commencez](#start) · [Navigation des fonctions](#features) · [Signature et résultat](#signing) · [Développement et construction](#build) · [Navigation dans le code source](#source)

Interaction de ![CitizenApp Interaction, SDK, CitizenChain et Division de service hors chaîne](overview.svg)

<a id="start"></a>

## Commencez

| Plateforme | Obtenir et installer |
|---|---|
| Android | Obtenez l'APK signé sur la page de version officielle de [Page officielle de la sortie](https://github.com/crcfrcn/citizenapp/releases) ou sur les canaux ouverts du site officiel ; AAB est utilisé pour la distribution en magasin |
| iOS | Utilisez le magasin ouvert sur le site officiel ou l'entrée autorisée pour la distribution des tests ; les chaînes spécifiques sont soumises à l'annonce officielle. |

Le code source prend en charge deux plates-formes mobiles. La version spécifique du produit téléchargeable est soumise à l'enregistrement de version correspondant. L'installation iOS nécessite des qualifications de signature et de distribution applicables.

1. Compte de préparation **.** Créez ou restaurez un portefeuille dans « Mon → Portefeuille → Mon portefeuille », ou ajoutez un compte public du portefeuille froid. Conservez les sauvegardes nécessaires et configurez la protection des appareils.
2. **Afficher l'identité.** Vérifiez CID, le statut d'identité et le compte lié dans « Mon → Identité » ; les affaires qui nécessitent un vrai nom, une identité de vote ou d'élection seront traitées conformément aux procédures du bureau d'enregistrement.
3. **Sélectionnez l'entreprise et le compte.** Lors du lancement d'un transfert ou d'une autre activité, vérifiez le compte de paiement ou de signature ; le compte par défaut et le compte de transaction unique ont leurs propres objectifs.
4. Révisé et autorisé par **. Le compte local** utilise l'autorisation de l'appareil pour signer, et le compte froid est analysé et examiné par CitizenWallet et le résultat de la signature est renvoyé.
5. **Voir les résultats réels.** Vérifiez les résultats de confirmation et d'exécution sur la page de transaction, de proposition ou d'entreprise, et continuez à interroger les éléments inachevés une fois le réseau restauré.

La création d'un portefeuille ne confère pas automatiquement la citoyenneté ou l'éligibilité au vote ; L'éligibilité réelle est déterminée par la validité de l'identité, la liaison du compte, la portée du vote et les règles de proposition correspondantes.

<a id="features"></a>

## ce que tu peux faire

| entrée ou fonction | Objectif principal |
|---|---|
| mon → identité | CID, statut d'identité, compte lié, confirmation d'identité prise en charge et modification de liaison |
| Mon → Portefeuille | Portefeuille et compte dérivé, compte par défaut, adresse QR code, solde et enregistrements |
| Actifs et transactions | Sélectionnez le compte de paiement, remplissez ou scannez l'adresse de paiement, transférez et vérifiez les résultats |
| Signatures multiples pour les particuliers | Afficher les membres et les seuils, gérer les propositions autorisées et les questions de cofinancement |
| OnChina | Vérifiez l'organisation et le mandat, consultez les propositions et participez à la gouvernance et au vote éligibles. |
| carré | Parcourez le contenu recommandé, suivi et de campagne, publiez des images, des vidéos et des articles, et gérez le contenu brouillon et publié. |
| Chat et contacts | Gérer les contacts, les messages, les médias, les appels et les conversations |
| Mon → Membre｜S'abonner | Abonnement de membre, de créateur et statut de service correspondant |
| Mon → Paramètres | Verrouillage d'application, plage de messages privés, plage de visibilité de la page d'accueil, liste noire, etc. |

Le portail correspondant de la banque de compensation gère la reliure, le dépôt, le retrait et le remplacement en fonction de l'activité actuellement prise en charge. La recharge de Stablecoin nécessite la vérification des actifs, du réseau, des informations de paiement et des résultats de paiement réels ; la confirmation de la signature des informations de recharge et le paiement effectif sont complétés séparément.

<a id="signing"></a>

## De la confirmation de l'utilisateur à la finalisation de l'activité

![Préparer les comptes, sélectionner les services, vérifier le contenu, autoriser les individus et traiter l’utilisation des résultats de requêtes](workflow.svg)

Deux appareils sont utilisés pour la signature à froid : CitizenApp lance l'activité et affiche le code de demande, CitizenWallet examine et signe hors ligne, et l'application analyse le code de réponse pour continuer la soumission et l'interrogation. Les clés privées des utilisateurs ne sont pas transmises au registre ou aux services hors chaîne ordinaires.

Les transactions en chaîne distinguent la préparation, la signature, la soumission, la confirmation finale et le résultat d'exécution ****. L'annulation du compte de service, le statut en chaîne CID et les actifs du portefeuille sont traités séparément ; lors de la modification d'un compte lié, l'autorisation originale du compte et la confirmation du compte cible doivent également être complétées.

Les communications et les divulgations ont des portées de données différentes. Chat utilise les processus de cryptage et de périphérique du module de communication correspondant ; les avatars, le contenu carré, les carnets d'adresses et les notifications sont traités selon leurs autorisations et règles de stockage respectives. La sauvegarde du portefeuille et la récupération de l'historique des discussions reposent sur leurs propres données et ne peuvent pas se remplacer.

<a id="build"></a>

## Développer, construire et livrer

L'application utilise Flutter/Dart et est divisée en espace de travail Dart en fonction de l'activité ; les comptes, les transactions, les signatures, les clients légers et les capacités d'analyse de code consomment CitizenSDK, et la partie de discussion native se trouve à `chat/mls/`.

### Préparation du code source

Le développement natif utilise les extractions `citizenchain/` et `citizensdk/` adjacentes, qui fournissent respectivement un langage partagé, un protocole et des ressources natives SDK ; La version et les fichiers de verrouillage doivent correspondre à la livraison cible. L'automatisation formelle sélectionne les données SDK et CitizenChain vérifiées en fonction de son processus.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Préparez d'abord la version déclarée de Flutter, Rust, Node.js, Android SDK/NDK ou Xcode/CocoaPods, ainsi que le package natif SDK de la même version. Voir l'entrée de dépendance [pubspec.yaml](../../../../pubspec.yaml), pour l'assemblage d'outils et de plates-formes, voir le script de construction [Construire le script](../../../../scripts/build.mjs), la déclaration de produit [Allégations de produit](../../../../scripts/config.mjs) et le flux de travail [Flux de travail](../../../../.github/workflows/).

L'entrée de compilation locale actuelle est :

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Choisissez une plateforme à la fois. Cette entrée est orientée vers l'environnement outil natif déclaré dans le code, utilisant le projet indépendant `build/<平台>/`, et ne couvre pas les projets existants. Il génère `TATA_COMPILE` pour une signature, une installation et une consommation ultérieures ; La compilation native iOS utilise des produits d'application non signés. L'APK/AAB officiel, l'IPA, la signature du magasin et la publication sont effectués selon le flux de travail correspondant.

Le projet complet sera également assemblé avec les spécifications originales de la chaîne, les illustrations du livre blanc, les ressources linguistiques, les scripts de page de recharge et les bibliothèques natives ; l'exécution de la compilation Flutter à elle seule ne peut pas prouver que ces ressources de livraison sont complètes.

### Inspection et réception des équipements

L’entrée de test du produit est [`lib/test/run.mjs`](../../../../lib/test/run.mjs). Le groupe d'hôtes nécessite un accès exclusif au répertoire absolu `WORK`, et le groupe de périphériques doit également fournir explicitement des périphériques isolés et des produits préparés. Les groupes de vérification d'hôte, de compilation, natifs, de bout en bout et de performances sont traités séparément ; les tests d’appareils ne doivent pas utiliser d’actifs réels ou d’opérations commerciales historiques non spécifiées.

<a id="source"></a>

## Navigation dans le code source

| chemin | Responsabilités |
|---|---|
| [`lib/`](../../../../lib/) | Lancement d'applications, navigation, sécurité et planification des tests |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Page de portefeuille, transactions en chaîne et accès en lecture en chaîne |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Portail de profil d'utilisateur, d'identité, d'adhésion et d'affaires publiques institutionnelles |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Interaction personnelle multi-signature avec des fonds institutionnels |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Communications, protocoles réseau et stockage local |
| [`8964/`](../../../../8964/) | Carré et Création |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Compensation du paiement et interaction de recharge |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Capacités natives de saisie et de périphérique de la plateforme |

## Documentation et produits associés

[Description des caractéristiques du produit](../../../../CitizenApp.md) · [CitizenChain et livres blancs](https://github.com/crcfrcn/citizenchain) · [Hors ligneCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

L'activité réelle dépend des capacités prises en charge par la chaîne cible, le serveur et la version installée. Le propre code indépendant adopte [MIT](../../../../LICENSE), et les codes dépendants et dérivés de tiers conservent leurs licences respectives.

---

Cette traduction est une traduction automatique ; les commandes, chemins et noms d'interface restent les mêmes et la signification technique est soumise au texte original en chinois simplifié. [简体中文](../../../../README.md)
