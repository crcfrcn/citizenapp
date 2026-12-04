<!-- readme-language-menu:start -->
<div align="right">
<details>
<summary><img src="../../language.svg" width="18" height="18" alt="Idioma"> <strong>Español</strong></summary>

<p>
<a href="../../../../README.md" lang="zh-CN" hreflang="zh-CN">简体中文</a><br>
<a href="../zh-TW/README.md" lang="zh-TW" hreflang="zh-TW">繁體中文</a><br>
<a href="../en/README.md" lang="en" hreflang="en">English</a><br>
<a href="../es/README.md" lang="es" hreflang="es">Español ✓</a><br>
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

<p align="center"><img src="../../../../assets/logo/icon192.png" width="96" alt="Logotipo CitizenApp"></p>

# CiudadanoApp · Ciudadano

**Administre identidad y activos, participe en asuntos públicos y comuníquese con contactos en su teléfono móvil.**

Citizen es una aplicación de red para iOS y Android, y también es el cliente de nodo ligero de CitizenChain. Organiza billeteras, identidades en cadena, transferencias, votación de propuestas, entradas institucionales, plazas y comunicaciones en un solo producto, permitiendo a los usuarios manejar negocios de acuerdo con sus propias identidades y autorizaciones.

CitizenChain incluye datos de identidad, activos y gobernanza, CitizenSDK proporciona capacidades básicas de cadena y cuenta, y CitizenServe proporciona los correspondientes servicios fuera de la cadena; esta aplicación es responsable de la interacción, la confirmación del usuario y la visualización de resultados.

[empezar](#start) · [Navegación de funciones](#features) · [Firma y resultado](#signing) · [Desarrollo y construcción](#build) · [Navegación del código fuente](#source)

Interacción de ![CitizenApp Interacción , SDK, CitizenChain y División de Servicio Fuera de Cadena](overview.svg)

<a id="start"></a>

## empezar

| Plataforma | Obtener e instalar |
|---|---|
| Android | Obtenga el APK firmado en la página de lanzamiento oficial [Página oficial de lanzamiento](https://github.com/crcfrcn/citizenapp/releases) o en los canales abiertos del sitio web oficial; AAB se utiliza para la distribución en tiendas. |
| iOS | Utilice la tienda abierta en el sitio web oficial o la entrada de distribución de prueba autorizada; los canales específicos están sujetos al anuncio oficial. |

El código fuente admite dos plataformas móviles. La versión específica del producto descargable está sujeta al registro de lanzamiento correspondiente. La instalación de iOS requiere calificaciones de firma y distribución aplicables.

1. Cuenta de preparación **.** Cree o restaure una billetera en "Mi → Billetera → Mi billetera", o agregue una cuenta pública de la billetera fría. Mantenga las copias de seguridad necesarias y configure la protección del dispositivo.
2. **Ver identidad.** Verifique CID, estado de identidad y cuenta vinculada en "Mi → Identidad"; Los negocios que requieran nombre real, identidad electoral o electoral se manejarán de acuerdo con los procedimientos de la oficina de registro.
3. **Seleccione negocio y cuenta.** Al iniciar una transferencia u otro negocio, verificar la cuenta de pago o firma; la cuenta predeterminada y la cuenta de transacción única tienen sus propios propósitos.
4. Revisado y autorizado por **. La cuenta local** utiliza la autorización del dispositivo para firmar, y CitizenWallet escanea y revisa la cuenta fría y el resultado de la firma se devuelve.
5. **Ver resultados reales.** Verifique los resultados de confirmación y ejecución en la transacción, propuesta o página comercial y continúe consultando elementos inacabados después de que se restablezca la red.

Crear una billetera no confiere automáticamente ciudadanía o elegibilidad para votar; la elegibilidad real está determinada por la validez de la identidad, la vinculación de la cuenta, el alcance de la votación y las reglas de propuesta correspondientes.

<a id="features"></a>

## que puedes hacer

| entrada o función | Propósito principal |
|---|---|
| mi → identidad | CID, estado de identidad, cuenta vinculada, confirmación de identidad admitida y cambio vinculante |
| Mi → Cartera | Cuenta billetera y derivada, cuenta predeterminada, dirección, código QR, saldo y registros |
| Activos y transacciones | Seleccione la cuenta de pago, complete o escanee la dirección de pago, transfiera y verifique los resultados |
| Múltiples firmas para individuos | Ver miembros y umbrales, manejar propuestas autorizadas y asuntos de cofinanciamiento |
| OnChina | Verifique la organización y la tenencia, vea propuestas y participe en la gobernanza y la votación elegibles. |
| cuadrado | Explore contenido recomendado, seguido y de campaña, publique imágenes, videos y artículos, y administre borradores y contenido publicado. |
| Chat y contactos | Administrar contactos, mensajes, medios, llamadas y conversaciones. |
| Mi → Miembro｜Suscribirse | Miembro, suscripción de creador y estado de servicio correspondiente |
| Mi → Configuración | Bloqueo de aplicaciones, rango de mensajes privados, rango de visibilidad de la página de inicio, lista negra, etc. |

El portal correspondiente del banco de compensación gestiona la vinculación, el depósito, el retiro y la sustitución de acuerdo con el negocio admitido actualmente. La recarga de Stablecoin requiere verificar los activos, la red, la información de pago y los resultados reales del pago; La confirmación de la firma de la información de recarga y el pago real se completan por separado.

<a id="signing"></a>

## Desde la confirmación del usuario hasta la finalización del negocio

![Preparar cuentas, seleccionar servicios, verificar contenido, autorizar a personas y procesar el uso de los resultados de la consulta](workflow.svg)

Se utilizan dos dispositivos para la firma en frío: CitizenApp inicia el negocio y muestra el código de solicitud, CitizenWallet revisa y firma sin conexión, y la aplicación escanea el código de respuesta para continuar enviando y consultando. Las claves privadas del usuario no se entregan al registro ni a los servicios ordinarios fuera de la cadena.

Las transacciones en cadena distinguen la preparación, la firma, el envío, la confirmación final y el resultado de la ejecución de ****. La cancelación de la cuenta de servicio, el estado en cadena de CID y los activos de la billetera se manejan por separado; al cambiar una cuenta vinculada, también se debe completar la autorización de la cuenta original y la confirmación de la cuenta de destino.

Las comunicaciones y divulgaciones tienen diferentes alcances de datos. Chat utiliza los procesos de cifrado y dispositivo del módulo de comunicación correspondiente; Los avatares, el contenido cuadrado, las libretas de direcciones y las notificaciones se procesan de acuerdo con sus respectivos permisos y reglas de almacenamiento. La copia de seguridad de la billetera y la recuperación del historial de chat dependen de sus propios datos y no pueden reemplazarse entre sí.

<a id="build"></a>

## Desarrollar, construir y entregar

La aplicación utiliza Flutter/Dart y se divide en el espacio de trabajo de Dart según el negocio; cuentas, transacciones, firmas, clientes ligeros y capacidades de escaneo de códigos consumen CitizenSDK, y la parte de chat nativa se encuentra en `chat/mls/`.

### Preparación del código fuente

El desarrollo nativo utiliza cajas adyacentes `citizenchain/` y `citizensdk/`, que proporcionan recursos nativos de lenguaje, protocolo y SDK compartidos, respectivamente; La versión y los archivos de bloqueo deben coincidir con la entrega de destino. La automatización formal selecciona los datos SDK y CitizenChain verificados según su proceso.

```text
workspace/
├── citizenchain/
├── citizensdk/
└── citizenapp/
```

Primero prepare la versión declarada de Flutter, Rust, Node.js, Android SDK/NDK o Xcode/CocoaPods, así como el paquete nativo SDK de la misma versión. Consulte la entrada de dependencia [pubspec.yaml](../../../../pubspec.yaml); para el ensamblaje de herramientas y plataformas, consulte el script de compilación [Construye el script](../../../../scripts/build.mjs), la declaración de producto [Afirmaciones del producto](../../../../scripts/config.mjs) y el flujo de trabajo [Flujo de trabajo](../../../../.github/workflows/).

La entrada de compilación local actual es:

```sh
node scripts/build.mjs compile android
node scripts/build.mjs compile ios
```

Elija una plataforma a la vez. Esta entrada está orientada al entorno de herramientas nativas declarado en el código, utilizando el proyecto independiente `build/<平台>/`, y no cubre proyectos existentes. Genera `TATA_COMPILE` para su posterior firma, instalación y consumo; La compilación nativa de iOS utiliza productos de aplicaciones sin firmar. El APK/AAB oficial, IPA, la firma y el lanzamiento de la tienda se completan de acuerdo con el flujo de trabajo correspondiente.

El proyecto completo también se ensamblará con las especificaciones originales de la cadena, ilustraciones en papel blanco, recursos lingüísticos, guiones de páginas de recarga y bibliotecas nativas; La ejecución de la compilación de Flutter por sí sola no puede demostrar que estos recursos de entrega estén completos.

### Inspección y aceptación de equipos.

La entrada de prueba del producto es [`lib/test/run.mjs`](../../../../lib/test/run.mjs). El grupo de hosts requiere acceso exclusivo al directorio absoluto `WORK` y el grupo de dispositivos también debe proporcionar explícitamente dispositivos aislados y productos preparados. Los grupos de verificación de host, compilación, nativos, de extremo a extremo y de rendimiento se manejan por separado; Las pruebas de dispositivos no deben utilizar activos reales ni operaciones comerciales históricas no especificadas.

<a id="source"></a>

## Navegación del código fuente

| camino | Responsabilidades |
|---|---|
| [`lib/`](../../../../lib/) | Lanzamiento de aplicaciones, navegación, seguridad y programación de pruebas. |
| [`wallet/`](../../../../wallet/)、[`onchain/`](../../../../onchain/)、[`chain/`](../../../../chain/) | Página de billetera, transacciones en cadena y acceso de lectura en cadena |
| [`user/`](../../../../user/)、[`citizen/`](../../../../citizen/) | Perfil de usuario, identidad, membresía y portal de asuntos públicos institucionales |
| [`personal/`](../../../../personal/)、[`multisig/`](../../../../multisig/) | Interacción personal multifirma con fondos institucionales. |
| [`chat/`](../../../../chat/)、[`network/`](../../../../network/)、[`storage/`](../../../../storage/) | Comunicaciones, protocolos de red y almacenamiento local. |
| [`8964/`](../../../../8964/) | Plaza y Creación |
| [`offchain/`](../../../../offchain/)、[`topup/`](../../../../topup/) | Liquidación de interacción de pago y recarga |
| [`android/`](../../../../android/)、[`ios/`](../../../../ios/) | Capacidades de entrada y dispositivo nativas de la plataforma |

## Documentación y productos relacionados.

[Descripción de la característica del producto](../../../../CitizenApp.md) · [CitizenChain y documentos técnicos](https://github.com/crcfrcn/citizenchain) · [DesconectadoCitizenWallet](https://github.com/crcfrcn/citizenwallet) · [CitizenSDK](https://github.com/crcfrcn/citizensdk) · [CitizenServe](https://github.com/crcfrcn/citizenserve)

El negocio real está sujeto a las capacidades admitidas por la cadena de destino, el servidor y la versión instalada. El código propio independiente adopta [MIT](../../../../LICENSE), y los códigos derivados y dependientes de terceros conservan sus respectivas licencias.

---

Esta traducción es una traducción automática; los comandos, rutas y nombres de interfaces siguen siendo los mismos y el significado técnico está sujeto al texto original en chino simplificado. [简体中文](../../../../README.md)
