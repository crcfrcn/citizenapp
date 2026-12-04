<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Idioma"> <strong>Português</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="../en/README.md" lang="en" hreflang="en">English</a><br>
<a href="../es/README.md" lang="es" hreflang="es">Español</a><br>
<a href="../fr/README.md" lang="fr" hreflang="fr">Français</a><br>
<a href="../de/README.md" lang="de" hreflang="de">Deutsch</a><br>
<a href="../it/README.md" lang="it" hreflang="it">Italiano</a><br>
<a href="../pt/README.md" lang="pt" hreflang="pt">Português ✓</a><br>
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

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="Logotipo CitizenApp"></p>

# CitizenApp · Cidadão

**Gerencie identidades e ativos, participe de assuntos públicos e comunique-se com contatos no seu celular.**

Citizen é um aplicativo de rede para iOS e Android e também é o cliente de nó leve do CitizenChain. Organiza carteiras, identidades on-chain, transferências, votação de propostas, entradas institucionais, praças e comunicações em um único produto, permitindo aos usuários realizar negócios de acordo com suas próprias identidades e autorizações.

CitizenChain carrega identidade, ativos e fatos de governança, CitizenSDK fornece recursos básicos de cadeia e conta e CitizenServe fornece serviços fora da cadeia correspondentes; este aplicativo é responsável pela interação, confirmação do usuário e exibição dos resultados.

[Comece](#start) · [Navegação de funções](#features) · [Assinatura e resultado](#signing) · [Desenvolvimento e construção](#build) · Navegação de código fonte [Navegação do código-fonte](#source)

Interação de ![CitizenApp Interação, SDK, CitizenChain e Divisão de Serviço Off-chain](overview.svg)

<a id="start"></a>

## Comece

| Plataforma | Obtenha e instale |
|---|---|
| Android | Obtenha o APK assinado na página oficial de lançamento do [Página oficial de lançamento](https://github.com/crcfrcn/citizenapp/releases) ou nos canais abertos do site oficial; AAB é usado para distribuição em lojas |
| iOS | Utilize a loja aberta no site oficial ou a entrada autorizada de distribuição de testes; os canais específicos estão sujeitos ao anúncio oficial. |

O código-fonte oferece suporte a duas plataformas móveis. A versão específica do produto para download está sujeita ao registro de lançamento correspondente. A instalação do iOS requer qualificações aplicáveis ​​de assinatura e distribuição.

1. Conta de preparação **.** Crie ou restaure uma carteira em "Minha → Carteira → Minha Carteira" ou adicione uma conta pública da carteira fria. Mantenha os backups necessários e configure a proteção do dispositivo.
2. **Visualizar identidade.** Verifique CID, status de identidade e conta vinculada em "Minha → Identidade"; negócios que exijam nome verdadeiro, voto ou identidade eleitoral serão tratados de acordo com os procedimentos do cartório de registro.
3. **Selecione empresa e conta.** Ao iniciar uma transferência ou outro negócio, verifique a conta de pagamento ou assinatura; a conta padrão e a conta de transação única têm suas próprias finalidades.
4. Revisado e autorizado por **. A conta local** usa autorização do dispositivo para assinar, e a conta fria é digitalizada e revisada por CitizenWallet e o resultado da assinatura é enviado de volta.
5. **Veja resultados reais.** Verifique os resultados de confirmação e execução na página de transação, proposta ou negócio e continue a consultar itens inacabados após a restauração da rede.

A criação de uma carteira não confere automaticamente cidadania ou elegibilidade para votar; a elegibilidade real é determinada pela validade da identidade, vinculação da conta, escopo de votação e regras da proposta correspondentes.

<a id="features"></a>

## o que você pode fazer

| entrada ou função | Objetivo principal |
|---|---|
| minha → identidade | CID, status de identidade, conta vinculada, confirmação de identidade suportada e alteração de vinculação |
| Minha → Carteira | Carteira e conta derivada, conta padrão, código QR de endereço, saldo e registros |
| Ativos e Transações | Selecione a conta de pagamento, preencha ou digitalize o endereço de pagamento, transfira e verifique os resultados |
| Múltiplas assinaturas para indivíduos | Visualize membros e limites, lide com propostas autorizadas e questões de cofinanciamento |
| OnChina | Verifique a organização e o mandato, visualize propostas e participe da governança e votação elegíveis |
| quadrado | Procure conteúdo recomendado, seguido e de campanha, publique imagens, vídeos e artigos e gerencie conteúdo rascunho e publicado |
| Bate-papo e contatos | Gerenciar contatos, mensagens, mídia, chamadas e conversas |
| Meu → Membro｜Inscrever-se | Membro, assinatura de criador e status de serviço correspondente |
| Minhas → Configurações | Bloqueio de aplicativos, alcance de mensagens privadas, alcance de visibilidade da página inicial, lista negra, etc. |

O portal relevante do banco de compensação trata da vinculação, depósito, saque e substituição de acordo com o negócio atualmente suportado. A recarga do Stablecoin requer verificação de ativos, rede, informações de pagamento e resultados reais de pagamento; a confirmação da assinatura das informações de recarga e o pagamento real são concluídos separadamente.

<a id="signing"></a>

## Da confirmação do usuário à conclusão do negócio

![Prepare contas, selecione serviços, verifique conteúdo, autorize indivíduos e processe o uso dos resultados das consultas](workflow.svg)

Dois dispositivos são usados para assinatura fria: CitizenApp inicia negócios e exibe o código de solicitação, CitizenWallet analisa e assina off-line e o aplicativo verifica o código de resposta para continuar enviando e consultando. As chaves privadas do usuário não são entregues ao registro ou aos serviços comuns fora da cadeia.

As transações on-chain distinguem a preparação, assinatura, envio, confirmação final e resultado da execução ****. Cancelamento da conta de serviço, status na rede CID e ativos da carteira são tratados separadamente; ao alterar uma conta vinculada, a autorização da conta original e a confirmação da conta de destino também devem ser concluídas.

As comunicações e divulgações têm escopos de dados diferentes. O Chat usa criptografia e processos de dispositivo do módulo de comunicação correspondente; avatares, conteúdo quadrado, catálogos de endereços e notificações são processados ​​de acordo com suas respectivas permissões e regras de armazenamento. O backup da carteira e a recuperação do histórico de bate-papo dependem de seus próprios dados e não podem substituir um ao outro.

<a id="build"></a>

## Desenvolver, construir e entregar

O aplicativo usa Flutter/Dart e é dividido em espaço de trabalho Dart de acordo com o negócio; contas, transações, assinaturas, clientes leves e recursos de digitalização de código consomem CitizenSDK, e a parte de bate-papo nativa está localizada em `chat/mls/`.

### Preparação do código-fonte

O desenvolvimento nativo usa checkouts `citizenchain/` e `citizensdk/` adjacentes, que fornecem recursos nativos de linguagem, protocolo e SDK compartilhados, respectivamente; a versão e os arquivos de bloqueio devem corresponder à entrega de destino. A automação formal seleciona os dados verificados do SDK e CitizenChain de acordo com seu processo.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Primeiro prepare a versão declarada de Flutter, Rust, Node.js, Android SDK/NDK ou Xcode/CocoaPods, bem como o pacote nativo SDK da mesma versão. Consulte a entrada de dependência [pubspec.yaml](../../../../pubspec.yaml), para montagem de ferramenta e plataforma, consulte o script de construção [Construa o script](../../../../scripts/build.mjs), declaração de produto [Alegações de produto](../../../../scripts/config.mjs) e fluxo de trabalho [Fluxo de trabalho](../../../../.github/workflows/).

A entrada de compilação local atual é:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Escolha uma plataforma de cada vez. Esta entrada é orientada para o ambiente de ferramenta nativo declarado no código, utilizando o projeto independente `build/<平台>/`, e não abrange projetos existentes. Emite `TATA_COMPILE` para posterior assinatura, instalação e consumo; A compilação nativa do iOS usa produtos de aplicativos não assinados. APK/AAB oficial, IPA, assinatura e liberação da loja são concluídos de acordo com o fluxo de trabalho correspondente.

O projeto completo também será montado com as especificações originais da cadeia, ilustrações em white paper, recursos de linguagem, scripts de páginas de recarga e bibliotecas nativas; executar a compilação do Flutter por si só não pode provar que esses recursos de entrega estão completos.

### Inspeção e aceitação de equipamentos

A entrada de teste do produto é [`lib/test/run.mjs`](../../../../lib/test/run.mjs). O grupo de hosts requer acesso exclusivo ao diretório absoluto `WORK` e o grupo de dispositivos também deve fornecer explicitamente dispositivos isolados e produtos preparados. Verificação de host, compilação, grupos nativos, ponta a ponta e desempenho são tratados separadamente; os testes de dispositivos não devem usar ativos reais ou operações comerciais históricas não especificadas.

<a id="source"></a>

## Navegação do código-fonte

| caminho | Responsabilidades |
|---|---|
| [`lib/`](../../../../lib/) | Lançamento de aplicativos, navegação, segurança e agendamento de testes |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Página da carteira, transações em cadeia e acesso de leitura em cadeia |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Perfil do usuário, identidade, associação e portal institucional de relações públicas |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Interação pessoal de múltiplas assinaturas com fundos institucionais |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Comunicações, protocolos de rede e armazenamento local |
| [`8964/`](../../../../8964/) | Quadrado e Criação |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Como limpar a interação de pagamento e recarga |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Capacidades nativas de entrada e dispositivo da plataforma |

## Documentação e produtos relacionados

[Descrição das características do produto](../../../../CitizenApp.md) · [CitizenChain e white papers](https://github.com/crcfrcn/citizenchain) · [Off-lineCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

O negócio real está sujeito aos recursos suportados pela cadeia de destino, servidor e versão instalada. O código próprio independente adota [MIT](../../../../LICENSE), e os códigos dependentes e derivados de terceiros mantêm suas respectivas licenças.

---

Esta tradução é uma tradução automática; os comandos, caminhos e nomes de interface permanecem os mesmos e o significado técnico está sujeito ao texto original em chinês simplificado. [简体中文](../../../../README.md)
