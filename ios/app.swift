// 应用启动、系统通道、受保护记录及生命周期。 / Application startup, system channel, protected record and lifecycle.

// 装配iOS原生通道，处理推送、屏幕保护、网络变化和钱包回跳及后台任务。 / Assemble iOS native channels to handle push, screen protection, network changes, wallet bounce and background tasks.

import Flutter
import CitizenSDK
import OSLog
import StoreKit
import Security
import Network
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var blurView: UIVisualEffectView?
  private var screenshotProtectionEnabled = false
  // 产品专用原生通道由 AppDelegate 强引用；钱包严档由共享 Flutter 插件自动注册。 / The product-specific native channel is strongly referenced by AppDelegate; the wallet strict file is automatically registered by the shared Flutter plug-in.
  private var sdkChannel: CitizenAppSdkChannel?
  private var systemProtectedDataChannel: SystemProtectedDataChannel?
  private var securityChannel: FlutterMethodChannel?
  private var networkChannel: FlutterEventChannel?
  private let networkChanges = NetworkChanges()
  fileprivate let chatOpens = ChatNotificationOpens()
  private var chatOpenChannel: FlutterEventChannel?
  private var permissionsChannel: FlutterMethodChannel?
  private var chatMediaChannel: ChatMediaChannel?
  private var chatStorageChannel: ChatStorageChannel?
  private var squareMediaChannel: SquareMediaChannel?
  private var updateChannel: FlutterMethodChannel?
  private var walletBackgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var walletBackgroundLeases = Set<String>()
  private var emergencyWipeBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    chatOpens.install()
    let result = super.application(application, didFinishLaunchingWithOptions: launchOptions)

    NotificationCenter.default.addObserver(
      self,
      selector: #selector(appWillResignActive),
      name: UIApplication.willResignActiveNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(appDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )

    NotificationCenter.default.addObserver(
      self, selector: #selector(walletAppDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil
    )
    NotificationCenter.default.addObserver(
      self, selector: #selector(walletSceneDidActivate(_:)),
      name: UIScene.didActivateNotification, object: nil
    )

    return result
  }



  /// 非 Scene 生命周期下接收钱包回跳。付款响应继续走 Relay，本 URL 只负责 / Receive wallet bounce under non-Scene lifecycle. Payment response continues to Relay, this URL is only responsible for
  /// 把仍持有 WebView provider 会话的 CitizenApp 拉回前台，不能再推一张 Flutter 路由。 / Pull CitizenApp, which still holds the WebView provider session, back to the foreground, and no more Flutter routes can be pushed.
  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if Self.isTopupCallback(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // UIScene 模式下 AppDelegate.window 在启动回调中尚未建立；必须使用 engine / In UIScene mode, AppDelegate.window has not been established in the startup callback; must use engine
    // 提供的 application registrar 注册通道，确保 iOS 16+ 首次启动也必然可用。 / The application registrar registration channel provided ensures that iOS 16+ will also be available for the first time.
    registerApplicationChannels(
      binaryMessenger: engineBridge.applicationRegistrar.messenger(),
      registrar: engineBridge.applicationRegistrar
    )
  }

  private func registerApplicationChannels(binaryMessenger: FlutterBinaryMessenger, registrar: FlutterApplicationRegistrar) {
    sdkChannel = CitizenAppSdkChannel(messenger: binaryMessenger, textures: registrar.textures())
    systemProtectedDataChannel = SystemProtectedDataChannel(binaryMessenger: binaryMessenger)
    chatStorageChannel = ChatStorageChannel(binaryMessenger: binaryMessenger)
    chatMediaChannel = ChatMediaChannel(binaryMessenger: binaryMessenger)
    // 授权会话直接由系统Keychain保存，不进入网页localStorage或用户订单库。 / The authorization session is directly saved by the system Keychain and does not enter the web page localStorage or user order library.
    let walletChannel = FlutterMethodChannel(name: "citizenapp/metamask", binaryMessenger: binaryMessenger)
    walletChannel.setMethodCallHandler { [weak self] call, result in
      do {
        if call.method == "phase" {
          guard Self.logTopupPhase(call.arguments) else { throw CocoaError(.coderInvalidValue) }
          result(nil)
          return
        }
        if call.method == "hold" || call.method == "release" {
          guard let args = call.arguments as? [String: Any],
                let leaseId = args["lease_id"] as? String,
                leaseId.range(of: #"^top_[0-9a-f]{32}$"#, options: .regularExpression) != nil
          else { throw CocoaError(.coderInvalidValue) }
          if call.method == "hold" {
            result(self?.holdWalletBackgroundTask(leaseId) ?? false)
          } else {
            self?.walletBackgroundLeases.remove(leaseId)
            if self?.walletBackgroundLeases.isEmpty == true {
              self?.endWalletBackgroundTask()
            }
            result(nil)
          }
          return
        }
        guard let args = call.arguments as? [String: Any],
              let key = args["key"] as? String,
              key.range(of: #"^mwp/[A-Za-z0-9._:/-]{1,252}$"#, options: .regularExpression) != nil
        else { throw CocoaError(.coderInvalidValue) }
        switch call.method {
        case "read": result(try Self.readWalletSession(key))
        case "write":
          let raw = args["value"]
          guard raw == nil || raw is NSNull || raw is String else { throw CocoaError(.coderInvalidValue) }
          let value = raw as? String
          guard (value?.utf8.count ?? 0) <= 16384 else { throw CocoaError(.coderInvalidValue) }
          try Self.writeWalletSession(key, value: value)
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch { result(FlutterError(code: "wallet_storage", message: "钱包会话保存不可用", details: nil)) }
    }

    squareMediaChannel = SquareMediaChannel(binaryMessenger: binaryMessenger, registrar: registrar)

    let securityChannel = FlutterMethodChannel(
      name: "citizenapp/security",
      binaryMessenger: binaryMessenger
    )
    securityChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "enableScreenshotProtection":
        self?.screenshotProtectionEnabled = true
        result(nil)
      case "disableScreenshotProtection":
        self?.screenshotProtectionEnabled = false
        self?.removeBlur()
        result(nil)
      case "beginEmergencyWipe":
        self?.beginEmergencyWipeBackgroundTask()
        result(nil)
      case "finishEmergencyWipe":
        self?.endEmergencyWipeBackgroundTask()
        result(nil)
      case "offbankDeviceKey", "offbankDeviceSign":
        do {
          guard let args = call.arguments as? [String: Any], let scope = args["scope"] as? String else {
            throw NSError(domain: "OffbankDevice", code: 1)
          }
          let key = try offbankDeviceKey(scope, existingOnly: args["existing"] as? Bool == true || call.method == "offbankDeviceSign")
          if call.method == "offbankDeviceSign" {
            guard let message = args["message"] as? String, message.utf8.count <= 512,
                  let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(message.utf8) as CFData, nil) else {
              throw NSError(domain: "OffbankDevice", code: 2)
            }
            result(FlutterStandardTypedData(bytes: signature as Data))
          } else {
            guard let publicKey = SecKeyCopyPublicKey(key),
                  let data = SecKeyCopyExternalRepresentation(publicKey, nil) else {
              throw NSError(domain: "OffbankDevice", code: 3)
            }
            result(FlutterStandardTypedData(bytes: data as Data))
          }
        } catch {
          result(FlutterError(code: "offbank_device", message: "本机清算会话密钥不可用", details: nil))
        }
      case "isDeviceRooted":
        result(AppDelegate.checkJailbreak())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.securityChannel = securityChannel

    let networkChannel = FlutterEventChannel(name: "citizenapp/network", binaryMessenger: binaryMessenger)
    networkChannel.setStreamHandler(networkChanges)
    self.networkChannel = networkChannel
    let chatOpenChannel = FlutterEventChannel(name: "citizenapp/chat_open", binaryMessenger: binaryMessenger)
    chatOpenChannel.setStreamHandler(chatOpens)
    self.chatOpenChannel = chatOpenChannel

    let permissionsChannel = FlutterMethodChannel(
      name: "citizenapp/permissions",
      binaryMessenger: binaryMessenger
    )
    permissionsChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "requestNotificationPermission":
        // iOS 通知授权必须由 App 主动发起，拒绝后不阻塞进入主界面。 / iOS notification authorization must be initiated by the App, and the main interface will not be blocked after rejection.
        UNUserNotificationCenter.current().requestAuthorization(
          options: [.alert, .badge, .sound]
        ) { granted, error in
          DispatchQueue.main.async {
            if let error = error {
              result(
                FlutterError(
                  code: "NOTIFICATION_PERMISSION_FAILED",
                  message: error.localizedDescription,
                  details: nil
                )
              )
            } else {
              result(granted)
            }
          }
        }
      case "getNotificationPermissionStatus":
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          let granted = settings.authorizationStatus == .authorized ||
            settings.authorizationStatus == .provisional
          DispatchQueue.main.async {
            result(granted)
          }
        }
      case "getApnsEnvironment":
        // APNs Token 的环境由最终 provisioning profile 决定，不能读取构建设置镜像， / The environment of APNs Token is determined by the final provisioning profile, and the build setting mirror cannot be read.
        // 也不能根据 Debug/Release 名称或 Dart 参数猜测。App Store/TestFlight 会移除 / Do not infer it from a Debug/Release name or Dart arguments either. App Store/TestFlight removes
        // embedded.mobileprovision，此时仅在真实收据存在时按 production 登记。 / Embedded.mobileprovision, at this time, only register according to production when the real receipt exists.
        do {
          result(try Self.currentApnsEnvironment())
        } catch {
          result(
            FlutterError(
              code: "APNS_ENVIRONMENT_INVALID",
              message: "当前应用签名配置缺少有效 APNs 环境",
              details: nil
            )
          )
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.permissionsChannel = permissionsChannel

    let updateChannel = FlutterMethodChannel(
      name: "citizenapp/update",
      binaryMessenger: binaryMessenger
    )
    updateChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "getPackageInfo":
        result(
          AppDelegate.packageInfo(
            infoDictionary: Bundle.main.infoDictionary ?? [:],
            bundleIdentifier: Bundle.main.bundleIdentifier ?? ""
          )
        )
      case "getStoreInfo":
        guard let id = Self.appStoreId(Bundle.main.infoDictionary ?? [:]) else {
          result(FlutterError(code: "STORE_UNAVAILABLE", message: "App Store商品登记不可用", details: nil))
          return
        }
        Task { @MainActor in
          guard let code = await Storefront.current?.countryCode,
                let country = Self.storeCountry(code) else {
            result(FlutterError(code: "STORE_UNAVAILABLE", message: "App Store商店地区不可用", details: nil))
            return
          }
          result(["appId": id, "country": country])
        }
      case "openStore":
        guard let id = Self.appStoreId(Bundle.main.infoDictionary ?? [:]),
              let url = URL(string: "https://apps.apple.com/app/id\(id)") else {
          result(FlutterError(code: "STORE_UNAVAILABLE", message: "App Store商品登记不可用", details: nil))
          return
        }
        UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.updateChannel = updateChannel
  }

  /// iOS 不允许应用自行退出后无限运行；这里只申请系统提供的有限后台时间。 / iOS does not allow the application to run indefinitely after exiting by itself; only the limited background time provided by the system is applied for here.
  /// 时间耗尽或进程终止后，已经落盘的 pending 门闩会在下次启动前继续擦除。 / After the time runs out or the process is terminated, the pending latch that has fallen will continue to be erased before the next start.
  private func beginEmergencyWipeBackgroundTask() {
    guard emergencyWipeBackgroundTask == .invalid else { return }
    emergencyWipeBackgroundTask = UIApplication.shared.beginBackgroundTask(
      withName: "EmergencyDataWipe"
    ) { [weak self] in
      self?.endEmergencyWipeBackgroundTask()
    }
  }

  private func endEmergencyWipeBackgroundTask() {
    guard emergencyWipeBackgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(emergencyWipeBackgroundTask)
    emergencyWipeBackgroundTask = .invalid
  }

  static func currentApnsEnvironment(
    bundle: Bundle = .main,
    fileManager: FileManager = .default
  ) throws -> String {
    let profileURL = bundle.url(
      forResource: "embedded",
      withExtension: "mobileprovision"
    )
    let profileData: Data?
    if let profileURL = profileURL {
      // 文件存在但无法读取时必须失败关闭，不能退化成 production。 / When the file exists but cannot be read, it must fail to close and cannot be degenerated into production.
      profileData = try Data(contentsOf: profileURL)
    } else {
      profileData = nil
    }
    let hasAppStoreReceipt = bundle.appStoreReceiptURL.map {
      fileManager.fileExists(atPath: $0.path)
    } ?? false
    return try apnsEnvironment(
      provisioningProfileData: profileData,
      hasAppStoreReceipt: hasAppStoreReceipt
    )
  }

  static func apnsEnvironment(
    provisioningProfileData: Data?,
    hasAppStoreReceipt: Bool
  ) throws -> String {
    guard let provisioningProfileData = provisioningProfileData else {
      guard hasAppStoreReceipt else {
        throw NSError(domain: "citizenapp.apns_environment", code: 1)
      }
      return "production"
    }

    let plistStartMarker = Data("<plist".utf8)
    let plistEndMarker = Data("</plist>".utf8)
    guard
      let plistStart = provisioningProfileData.range(of: plistStartMarker)?.lowerBound,
      let plistEnd = provisioningProfileData.range(
        of: plistEndMarker,
        in: plistStart..<provisioningProfileData.endIndex
      )?.upperBound
    else {
      throw NSError(domain: "citizenapp.apns_environment", code: 2)
    }

    let plistData = Data(provisioningProfileData[plistStart..<plistEnd])
    guard
      let profile = try PropertyListSerialization.propertyList(
        from: plistData,
        options: [],
        format: nil
      ) as? [String: Any],
      let entitlements = profile["Entitlements"] as? [String: Any],
      let entitlement = entitlements["aps-environment"] as? String
    else {
      throw NSError(domain: "citizenapp.apns_environment", code: 3)
    }

    switch entitlement {
    case "development":
      return "sandbox"
    case "production":
      return "production"
    default:
      throw NSError(domain: "citizenapp.apns_environment", code: 4)
    }
  }

  @objc private func appWillResignActive() {
    _ = Self.logTopupPhase("app_inactive")
    guard screenshotProtectionEnabled else { return }
    addBlur()
  }

  private func holdWalletBackgroundTask(_ leaseId: String) -> Bool {
    if walletBackgroundTask == .invalid {
      walletBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CitizenTopup") { [weak self] in
        _ = Self.logTopupPhase("ios_hold_expired")
        self?.walletBackgroundLeases.removeAll()
        self?.endWalletBackgroundTask()
      }
    }
    guard walletBackgroundTask != .invalid else { return false }
    walletBackgroundLeases.insert(leaseId)
    return true
  }

  @objc private func walletAppDidEnterBackground() {
    _ = Self.logTopupPhase("ios_app_background")
  }

  @objc private func walletSceneDidActivate(_ notification: Notification) {
    if notification.object is UIWindowScene {
      _ = Self.logTopupPhase("ios_scene_active")
    }
  }

  private func endWalletBackgroundTask() {
    let task = walletBackgroundTask
    guard task != .invalid else { return }
    walletBackgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(task)
  }

  @objc private func appDidBecomeActive() {
    _ = Self.logTopupPhase("app_active")
    removeBlur()
  }

  private func addBlur() {
    guard blurView == nil, let keyWindow = window else { return }
    let blur = UIVisualEffectView(effect: UIBlurEffect(style: .light))
    blur.frame = keyWindow.bounds
    blur.tag = 999
    keyWindow.addSubview(blur)
    blurView = blur
  }

  private func removeBlur() {
    blurView?.removeFromSuperview()
    blurView = nil
  }

  private static func checkJailbreak() -> Bool {
    #if targetEnvironment(simulator)
    return false
    #else
    let paths = [
      "/Applications/Cydia.app",
      "/Library/MobileSubstrate/MobileSubstrate.dylib",
      "/bin/bash", "/usr/sbin/sshd", "/etc/apt",
      "/private/var/lib/apt/",
      "/usr/bin/ssh",
      "/var/lib/cydia",
      "/var/cache/apt",
      "/var/jb",
    ]
    for path in paths {
      if FileManager.default.fileExists(atPath: path) { return true }
    }
    let testPath = "/private/jailbreak_test_\(UUID().uuidString)"
    do {
      try "test".write(toFile: testPath, atomically: true, encoding: .utf8)
      try FileManager.default.removeItem(atPath: testPath)
      return true
    } catch {
      return false
    }
    #endif
  }

  private static func walletSessionQuery(_ key: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.crcfrcn.citizenapp") + ".metamask",
     kSecAttrAccount as String: key]
  }

  private static func readWalletSession(_ key: String) throws -> String? {
    var query = walletSessionQuery(key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var raw: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &raw)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = raw as? Data,
          let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadUnknown) }
    return text
  }

  private static func writeWalletSession(_ key: String, value: String?) throws {
    let query = walletSessionQuery(key)
    guard let value else {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw CocoaError(.fileWriteUnknown) }
      return
    }
    let data = Data(value.utf8)
    let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    if status == errSecItemNotFound {
      var item = query
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
    } else if status != errSecSuccess { throw CocoaError(.fileWriteUnknown) }
  }

  private static let topupLog = OSLog(subsystem: "ios.citizenapp", category: "topup")

  /// 只接受固定观察阶段和唤起原因；经USB系统控制台读取，不接收业务资料。 / Only fixed observation stage and triggering reasons are accepted; read by the USB system console and do not receive business data.
  static func logTopupPhase(_ value: Any?) -> Bool {
    guard let state = value as? String,
          [
            "connect_requested",
            "connect_ready",
            "connect_resolved",
            "connect_expired",
            "ios_hold_ready",
            "ios_hold_unavailable",
            "ios_hold_expired",
            "ios_app_background",
            "ios_scene_active",
            "ios_cancel_background",
            "ios_cancel_not_background",
            "session_reused",
            "transaction_requested",
            "result_received",
            "bridge_received",
            "bridge_verified",
            "bridge_untrusted",
            "reply_requested",
            "reply_completed",
            "reply_untrusted",
            "link_requested",
            "link_delivered",
            "link_inactive",
            "link_urlInvalid",
            "link_parameterInvalid",
            "link_systemRejected",
            "link_systemError",
            "app_inactive",
            "app_active",
          ].contains(state) else { return false }
    os_log("[CitizenTopup] stage=payment state=%{public}@", log: topupLog, type: .default, state)
    return true
  }

  static func isTopupCallback(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "citizenapp" &&
      url.host?.lowercased() == "topup"
  }

  /// 商品ID是正式登记的公开元数据，不能由Dart指定任意跳转目标。 / The commodity ID is a officially registered public metadata, and Dart cannot specify arbitrary jump targets.
  static func appStoreId(_ info: [String: Any]) -> String? {
    guard let id = info["AppStoreId"] as? String,
          id.range(of: "^[0-9]+$", options: .regularExpression) != nil else { return nil }
    return id
  }

  /// StoreKit使用三字母地区码，Foundation规范化为Apple公开查询所需的两字母码。 / StoreKit uses a three-letter area code, and Foundation standardizes the two-letter code required for Apple's public query.
  static func storeCountry(_ code: String) -> String? {
    let locale = Locale(identifier: "und_" + code)
    let country = locale.region?.identifier
    guard let country, country.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil else { return nil }
    return country
  }

  /// 把 iOS 安装包版本整理成与 Android `getPackageInfo` 相同的跨端结构。 / Organize the iOS installation package version into the same cross-end structure as Android `getPackageInfo`.
  static func packageInfo(
    infoDictionary: [String: Any],
    bundleIdentifier: String
  ) -> [String: Any] {
    let versionName = infoDictionary["CFBundleShortVersionString"] as? String ?? ""
    let buildText = infoDictionary["CFBundleVersion"] as? String ?? "0"
    return [
      "packageName": bundleIdentifier,
      "versionName": versionName,
      "versionCode": Int(buildText) ?? 0,
    ]
  }
}

// 钱包回跳的场景处理与应用入口同属一个原生源文件。 / The scene processing of the wallet bounce belongs to the same native source file as the application entrance.
class SceneDelegate: FlutterSceneDelegate {
  private var snapshotArtwork: UIView?
  private var launchWindow: UIWindow?
  private var launchDisplayLink: CADisplayLink?
  private var launchVisibleAt: DispatchTime?
  private var launchFrameReady = false
  private var launchExit: DispatchWorkItem?

  private func launchArtworkController() -> UIViewController? {
    guard let name = Bundle.main.object(forInfoDictionaryKey: "UILaunchStoryboardName") as? String,
          !name.isEmpty else { return nil }
    return UIStoryboard(name: name, bundle: .main).instantiateInitialViewController()
  }

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let response = connectionOptions.notificationResponse {
      (UIApplication.shared.delegate as? AppDelegate)?.chatOpens.capture(response)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    guard let window, let windowScene = scene as? UIWindowScene,
          let controller = window.rootViewController as? FlutterViewController,
          let artwork = launchArtworkController() else { return }

    // 继续显示系统首屏的 storyboard，避免 Flutter 的根视图就绪时盖住启动画面。
    let overlay = UIWindow(windowScene: windowScene)
    overlay.frame = window.frame
    overlay.windowLevel = UIWindow.Level(rawValue: window.windowLevel.rawValue + 1)
    overlay.rootViewController = artwork
    launchWindow = overlay
    overlay.isHidden = false
    controller.splashScreenView = nil
    controller.setFlutterViewDidRenderCallback { [weak self] in
      guard let self else { return }
      launchFrameReady = true
      finishLaunchWhenReady()
    }
    if scene.activationState == .foregroundActive { trackLaunchVisibility() }
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    trackLaunchVisibility()
  }

  private func trackLaunchVisibility() {
    guard launchWindow != nil, launchVisibleAt == nil, launchDisplayLink == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(markLaunchVisible(_:)))
    launchDisplayLink = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func markLaunchVisible(_ link: CADisplayLink) {
    link.invalidate()
    launchDisplayLink = nil
    guard launchWindow?.windowScene?.activationState == .foregroundActive else { return }
    // 从激活后的显示刷新开始计时，预留下一次画面提交。
    launchVisibleAt = DispatchTime.now() + link.duration
    finishLaunchWhenReady()
  }

  private func finishLaunchWhenReady() {
    guard launchWindow != nil, let since = launchVisibleAt,
          launchFrameReady, launchExit == nil else { return }
    let exit = DispatchWorkItem { [weak self] in
      self?.launchWindow?.isHidden = true
      self?.launchWindow = nil
      self?.launchExit = nil
    }
    launchExit = exit
    // 场景激活后系统仍可能完成启动过渡，留出 250ms 保护完整画面的两秒下限。
    DispatchQueue.main.asyncAfter(deadline: since + .milliseconds(2250), execute: exit)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    // 在系统保存后台快照前声明下次启动优先使用当前 storyboard。
    UIApplication.shared.ignoreSnapshotOnNextApplicationLaunch()
    launchDisplayLink?.invalidate()
    launchDisplayLink = nil
    launchExit?.cancel()
    launchExit = nil
    launchVisibleAt = nil
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)
    // 若系统仍取快照，快照复用同一个 storyboard 和窗口坐标。
    if snapshotArtwork == nil, let window, let artwork = launchArtworkController()?.view {
      artwork.frame = window.bounds
      artwork.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      window.addSubview(artwork)
      artwork.layoutIfNeeded()
      snapshotArtwork = artwork
    }
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    snapshotArtwork?.removeFromSuperview()
    snapshotArtwork = nil
    super.sceneWillEnterForeground(scene)
  }

  /// iOS 13+ 的钱包回跳进入 Scene。命中专用地址时只恢复当前界面；其他 URL 仍交给 / The wallet of iOS 13+ bounces back into the Scene. Only the current interface is restored when the dedicated address is hit; other URLs are still handed over to
  /// FlutterSceneDelegate，避免 充值钱包回跳被 MaterialApp 当成页面路由。 / FlutterSceneDelegate, avoid the top-up wallet rebound being treated as a page route by MaterialApp.
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    if URLContexts.contains(where: { AppDelegate.isTopupCallback($0.url) }) {
      return
    }
    super.scene(scene, openURLContexts: URLContexts)
  }
}

// 系统路径事件只交付可用性，不提供网络标识，不轮询或发HTTP探测。 / System path events only deliver availability, do not provide network identification, do not poll or send HTTP detection.
private final class NetworkChanges: NSObject, FlutterStreamHandler {
  private var monitor: NWPathMonitor?
  private var generation = 0
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    monitor?.cancel(); generation += 1
    let current = generation, monitor = NWPathMonitor()
    self.monitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      let available = path.status == .satisfied
      DispatchQueue.main.async { [weak self] in
        guard self?.generation == current else { return }
        events(available)
      }
    }
    monitor.start(queue: DispatchQueue(label: "citizenapp.network"))
    return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    generation += 1; monitor?.pathUpdateHandler = nil; monitor?.cancel(); monitor = nil
    return nil
  }
  deinit { monitor?.cancel() }
}

/// 原生 APNs 点击只交付邮箱唤醒，其他通知沿用现有代理。
final class ChatNotificationOpens: NSObject, FlutterStreamHandler, UNUserNotificationCenterDelegate {
  private weak var downstream: UNUserNotificationCenterDelegate?
  private var sink: FlutterEventSink?
  private var pending: [String: String]?

  func install() {
    let center = UNUserNotificationCenter.current()
    downstream = center.delegate
    center.delegate = self
  }

  static func payload(_ userInfo: [AnyHashable: Any]) -> [String: String]? {
    guard userInfo["event"] as? String == "chat_wake",
          let id = userInfo["notice_id"] as? String,
          id.utf8.count == 64,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return nil }
    return ["event": "chat_wake", "notice_id": id]
  }

  func capture(_ response: UNNotificationResponse) {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          let payload = Self.payload(response.notification.request.content.userInfo)
    else { return }
    // 冷启动时引擎的事件订阅可能尚未建立。
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if let sink = self.sink { sink(payload) } else { self.pending = payload }
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    let saved = pending
    pending = nil
    if let saved { events(saved) }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    capture(response)
    if downstream?.userNotificationCenter?(
      center, didReceive: response, withCompletionHandler: completionHandler
    ) == nil { completionHandler() }
  }

  override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || downstream?.responds(to: selector) == true
  }

  override func forwardingTarget(for selector: Selector!) -> Any? {
    if downstream?.responds(to: selector) == true { return downstream }
    return super.forwardingTarget(for: selector)
  }
}

// 在后台队列保护App记录和数据库，以原生文件锁执行原子CAS。 / Protect app records and databases on a background queue, using a native file lock for atomic compare-and-swap.

import Foundation
import Darwin

/// App所属记录与User库系统保护。没有密钥生成、签名、解封或生物识别入口。 / App belongs to the record and the User library system protection. There is no key generation, signature, unblocking or biometric entry.
final class SystemProtectedDataChannel {
  private let channel: FlutterMethodChannel
  init(binaryMessenger: FlutterBinaryMessenger) {
    // 文件锁竞争和同步落盘都留在Flutter串行后台队列，不能阻塞主线程处理触摸/场景事件。 / File lock competition and synchronous disk drop are left in the Flutter serial background queue, and cannot block the main thread to process touch/scene events.
    guard let queue = binaryMessenger.makeBackgroundTaskQueue?() else {
      preconditionFailure("系统保护存储需要Flutter后台任务队列")
    }
    channel = FlutterMethodChannel(name: "citizenapp/system_protected_data", binaryMessenger: binaryMessenger,
      codec: FlutterStandardMethodCodec.sharedInstance(), taskQueue: queue)
    channel.setMethodCallHandler { call, result in
      do {
        switch call.method {
        case "prepareRecords": result(try Self.prepareRecords().path)
        case "compareRecords":
          guard let args = call.arguments as? [String: Any], args.count == 3,
                let name = args["name"] as? String, let next = args["next"] as? String,
                args["expected"] is NSNull || args["expected"] is String else { throw CocoaError(.fileReadInvalidFileName) }
          result(try Self.compareRecordFile(root: Self.prepareRecords(), name: name, expected: args["expected"] as? String, next: next))
        case "protectUserDatabase":
          guard let args = call.arguments as? [String: Any], args.count == 1,
                let directory = args["directory"] as? String else { throw CocoaError(.fileReadInvalidFileName) }
          try Self.protectUserDatabase(directory); result(nil)
        case "eraseObsoleteDataMaterial": try Self.eraseObsoleteDataMaterial(); result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "system_protection_unavailable", message: "系统保护存储不可用", details: nil))
      }
    }
  }
  private static func support() throws -> URL {
    guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      throw CocoaError(.fileNoSuchFile)
    }
    let canonical = root.resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
    return canonical
  }
  static func protect(_ url: URL) throws {
    let manager = FileManager.default
    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    // 拒绝符号链接；系统路径别名不按字符串差异拒绝。 / Reject symbolic links; system path alias is not rejected according to string differences.
    guard values.isSymbolicLink != true else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
      .posixPermissions: values.isDirectory == true ? 0o700 : 0o600], ofItemAtPath: url.path)
    var target = url
    var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
    try target.setResourceValues(excluded)
    guard try manager.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType ==
            .completeUntilFirstUserAuthentication,
          (try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ==
            (values.isDirectory == true ? 0o700 : 0o600),
          try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
      throw CocoaError(.fileWriteUnknown)
    }
  }
  static func prepareRecords() throws -> URL {
    let target = try support().appendingPathComponent("citizenapp_records", isDirectory: true)
    let manager = FileManager.default
    if !manager.fileExists(atPath: target.path) {
      try manager.createDirectory(at: target, withIntermediateDirectories: false,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o700])
    }
    try protect(target)
    for file in try manager.contentsOfDirectory(at: target, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
      guard ["identity.json", "lock.json", "registration.json", "identity.json.lock", "lock.json.lock",
             "identity.json.part", "lock.json.part", "registration.json.lock", "registration.json.part"].contains(file.lastPathComponent) else {
        throw CocoaError(.fileReadInvalidFileName)
      }
      try protect(file)
    }
    let descriptor = open(target.path, O_RDONLY | O_DIRECTORY)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(descriptor) }
    guard fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
    return target
  }
  /// 原生文件描述符锁覆盖完整比较与提交；Dart进程级锁不能隔离同进程的多个isolate。 / The native file descriptor lock covers the complete comparison and submission; the Dart process-level lock cannot isolate multiple isolates of the same process.
  static func compareRecordFile(root: URL, name: String, expected: String?, next: String) throws -> Bool {
    guard ["identity.json", "lock.json", "registration.json"].contains(name), next.utf8.count <= 262144,
          let bytes = next.data(using: .utf8),
          let values = try JSONSerialization.jsonObject(with: bytes) as? [String: String] else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    _ = values
    try protect(root)
    let target = root.appendingPathComponent(name)
    let part = root.appendingPathComponent(name + ".part")
    let lock = root.appendingPathComponent(name + ".lock")
    for file in [target, part, lock] where FileManager.default.fileExists(atPath: file.path) {
      let type = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
      guard type.isSymbolicLink != true, type.isRegularFile == true else { throw CocoaError(.fileReadInvalidFileName) }
      try protect(file)
    }
    let descriptor = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { _ = flock(descriptor, LOCK_UN) }
    let existing = FileManager.default.fileExists(atPath: target.path) ? try String(contentsOf: target, encoding: .utf8) : nil
    guard existing == expected else { return false }
    guard FileManager.default.createFile(atPath: part.path, contents: nil,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o600]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let handle = try FileHandle(forWritingTo: part)
    do { try handle.write(contentsOf: bytes); try handle.synchronize(); try handle.close() }
    catch { try? handle.close(); throw error }
    try protect(part)
    guard rename(part.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    try protect(target); try protect(lock)
    let parent = open(root.path, O_RDONLY | O_DIRECTORY)
    guard parent >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(parent) }
    guard fsync(parent) == 0, try String(contentsOf: target, encoding: .utf8) == next else { throw CocoaError(.fileWriteUnknown) }
    return true
  }

  static func protectUserDatabase(_ directory: String) throws {
    let root = try support()
    guard URL(fileURLWithPath: directory).standardizedFileURL.path == root.path else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    // 首次开库前给父目录设置继承保护；只对User数据库文件排除备份，不遍历其他业务库。 / Set inheritance protection for the parent directory before opening the library for the first time; only exclude backup for User database files, and do not traverse other business libraries.
    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
      ofItemAtPath: root.path)
    for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
      if file.lastPathComponent == "citizenapp_user.isar" ||
          file.lastPathComponent.hasPrefix("citizenapp_user.isar.") {
        try protect(file)
      }
    }
  }
  static func eraseObsoleteDataMaterial() throws {
    // 只查询公开标签，不索取秘密或钥引用；只删除已核验属于旧App数据金库的命名空间。 / Only query public tags, do not ask for secret or key references; only delete the namespace that has been verified as belonging to the old App data vault.
    var attributes: CFTypeRef?
    let status = SecItemCopyMatching([kSecClass: kSecClassKey, kSecReturnAttributes: true,
      kSecMatchLimit: kSecMatchLimitAll] as CFDictionary, &attributes)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw CocoaError(.fileWriteUnknown) }
    for item in attributes as? [[String: Any]] ?? [] {
      guard let tag = item[kSecAttrApplicationTag as String] as? Data,
            let label = String(data: tag, encoding: .utf8) else { continue }
      let prefix = "citizenapp.device_data_key."
      let owned = label.hasPrefix(prefix) && !label.dropFirst(prefix.count).isEmpty &&
        label.dropFirst(prefix.count).allSatisfy({ $0.isASCII && $0.isNumber })
      if owned || label == "fss.enclave.flutter_secure_storage_service" {
        try deleteItem([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag])
      }
    }
    // 官方插件默认service只由App旧通用存储使用；CitizenSDK钱包不依赖该插件。 / The default service of the official plug-in is only used by the old general storage of the App; the CitizenSDK wallet does not depend on the plug-in.
    try deleteItem([kSecClass: kSecClassGenericPassword, kSecAttrService: "flutter_secure_storage_service"])
  }
  private static func deleteItem(_ query: [CFString: Any]) throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound,
          SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound else {
      throw CocoaError(.fileWriteUnknown)
    }
  }
}

// 设备会话密钥仅驻留本机安全隔区，签署结果才交给清算行。
private func offbankDeviceKey(_ scope: String, existingOnly: Bool) throws -> SecKey {
  guard scope.utf8.count == 64, scope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
    throw NSError(domain: "OffbankDevice", code: 1)
  }
  let tag = Data(("citizenapp.offbank." + scope).utf8)
  let query: [String: Any] = [
    kSecClass as String: kSecClassKey,
    kSecAttrApplicationTag as String: tag,
    kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
    kSecReturnRef as String: true,
  ]
  var existing: CFTypeRef?
  let status = SecItemCopyMatching(query as CFDictionary, &existing)
  if status == errSecSuccess, let existing { return (existing as! SecKey) }
  guard !existingOnly, status == errSecItemNotFound,
        let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil),
        let key = SecKeyCreateRandomKey([
          kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
          kSecAttrKeySizeInBits as String: 256,
          kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
          kSecPrivateKeyAttrs as String: [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: tag,
            kSecAttrAccessControl as String: access,
          ],
        ] as CFDictionary, nil) else {
    throw NSError(domain: "OffbankDevice", code: 2)
  }
  return key
}

// App 通道只投影 SDK 的公开结果和受控资源。
@MainActor
private final class CitizenAppSdkChannel: NSObject, FlutterStreamHandler {
  private let channel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel
  private let textures: FlutterTextureRegistry
  private var sink: FlutterEventSink?
  private var sessions: [String: CitizenSdk] = [:]
  private var resources: [String: AnyObject] = [:]
  private var owners: [String: String] = [:]
  private var closed: [String: String] = [:]
  private var cancellations: [String: () throws -> Bool] = [:]
  private var cameraTextures: [String: (Int64, CitizenAppSdkTexture)] = [:]
  init(messenger: FlutterBinaryMessenger, textures: FlutterTextureRegistry) {
    self.textures = textures
    channel = FlutterMethodChannel(name: "citizenapp/sdk", binaryMessenger: messenger)
    eventChannel = FlutterEventChannel(name: "citizenapp/sdk/events", binaryMessenger: messenger)
    super.init()
    eventChannel.setStreamHandler(self)
    channel.setMethodCallHandler { [weak self] call, result in
      let transferID = Self.traceTransferID(call)
      Self.traceTransfer(transferID, stage: "ios_channel_receive")
      Task { @MainActor in
        Self.traceTransfer(transferID, stage: "ios_channel_main_actor")
        guard let self else {
          Self.traceTransfer(transferID, stage: "ios_flutter_result", outcome: "closed")
          result(FlutterError(code: "citizensdk.invalid_state", message: "App SDK host is closed", details: nil))
          return
        }
        do {
          let value = try await self.dispatch(call.method, call.arguments as? [String: Any] ?? [:])
          Self.traceTransfer(transferID, stage: "ios_flutter_result", outcome: "success")
          result(value)
        } catch {
          Self.traceTransfer(transferID, stage: "ios_flutter_result", outcome: "failed")
          result(self.failure(error))
        }
      }
    }
  }
  private nonisolated static func traceTransferID(_ call: FlutterMethodCall) -> String? {
    guard call.method == "confirmOnchainTransfer",
          ProcessInfo.processInfo.environment["CITIZENSDK_TRANSACTION_DIAGNOSTICS"] == "1",
          let args = call.arguments as? [String: Any], let id = args["diagnosticTransferId"] as? String,
          id.range(of: "^0x[0-9a-f]{32}$", options: .regularExpression) != nil else { return nil }
    return id
  }
  private nonisolated static func traceTransfer(_ id: String?, stage: String, outcome: String = "-") {
    guard let id else { return }
    let now = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    try? FileHandle.standardError.write(contentsOf: Data(
      "CITIZENAPP_IOS_TX_DIAG at_us=\(now) stage=\(stage) transfer_id=\(id) result=\(outcome)\n".utf8
    ))
  }
  nonisolated func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? { MainActor.assumeIsolated { sink = events; return nil } }
  nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? { MainActor.assumeIsolated { sink = nil; return nil } }
  private func text(_ a: [String: Any], _ key: String) throws -> String {
    guard let value = a[key] as? String else { throw CitizenSDKError(.invalidArgument, "Missing App SDK text") }; return value
  }
  private func data(_ a: [String: Any], _ key: String) throws -> Data {
    guard let value = a[key] as? FlutterStandardTypedData else { throw CitizenSDKError(.invalidArgument, "Missing App SDK bytes") }; return value.data
  }
  private func number(_ a: [String: Any], _ key: String) throws -> UInt64 {
    guard let value = UInt64(String(describing: a[key] ?? "")) else { throw CitizenSDKError(.invalidArgument, "Invalid App SDK integer") }; return value
  }
  private func hex(_ text: String) throws -> Data {
    guard text.hasPrefix("0x"), text.count % 2 == 0 else { throw CitizenSDKError(.invalidArgument, "Invalid hex") }
    let bytes = Array(text.dropFirst(2).utf8)
    var output = Data()
    for index in stride(from: 0, to: bytes.count, by: 2) {
      guard let value = UInt8(String(decoding: bytes[index..<index+2], as: UTF8.self), radix: 16) else { throw CitizenSDKError(.invalidArgument, "Invalid hex") }; output.append(value)
    }
    return output
  }
  private func block(_ a: [String: Any]) throws -> CitizenBlockRef {
    guard let value = a["block"] as? [String: Any] else { throw CitizenSDKError(.invalidArgument, "Missing block") }
    return try CitizenBlockRef(hash: data(value, "hash"), number: number(value, "number"), finality: text(value, "finality") == "finalized" ? .finalized : .best)
  }
  private func failure(_ error: Error) -> FlutterError {
    guard let sdk = error as? CitizenSDKError else { return FlutterError(code: "citizensdk.invalid_argument", message: "App SDK input or result is invalid", details: nil) }
    return FlutterError(code: "citizensdk.\(sdk.code.rawValue)", message: sdk.message, details: ["stage": String(describing: sdk.stage)])
  }
  private func emit(_ owner: String, _ type: String, _ fields: [String: Any] = [:]) {
    sink?(["session": owner, "type": type].merging(fields) { _, new in new })
  }
  private func event(_ owner: String, _ event: CitizenSDKEvent) throws {
    switch event {
    case .historyChanged(let sequence): emit(owner, "historyChanged", ["sequence": String(sequence)])
    case .walletChanged(let sequence): emit(owner, "walletChanged", ["sequence": String(sequence)])
    case .finalizedBlockChanged(let sequence, let block): emit(owner, "finalizedBlockChanged", ["sequence": String(sequence), "finalized": try wire(block)])
    case .lifecycleChanged(let sequence, let state): emit(owner, "lifecycleChanged", ["sequence": String(sequence), "lifecycle": try wire(state)])
    case .capabilitiesChanged(let sequence, let snapshot): emit(owner, "capabilitiesChanged", ["sequence": String(sequence), "snapshot": try wire(snapshot)])
    }
  }
  private func own(_ owner: String, _ value: AnyObject) -> String {
    let id = UUID().uuidString; resources[id] = value; owners[id] = owner; return id
  }
  private func resource<T>(_ owner: String, _ id: String, _ type: T.Type) throws -> T {
    guard owners[id] == owner, let value = resources[id] as? T else { throw CitizenSDKError(.invalidHandle, "App SDK resource is closed") }; return value
  }
  private func pack(_ owner: String, _ value: Any) throws -> Any {
    switch value {
    case let value as CitizenSDKPreparedWallet: return ["resource": own(owner, value)]
    case let value as CitizenWalletInspection:
      // 成功编码后才交付资源 ID。失败时仍由桥接归还同一检查资源。
      do {
        guard sink != nil else { throw CitizenSDKError(.cancelled, "Wallet inspection has no receiver") }
        let state = try wire(value.state)
        return ["resource": own(owner, value), "state": state]
      } catch {
        let encodingFailure = error
        do { try value.release() }
        catch { walletReadFailure(error, method: "inspectWallets", step: "resource_release") }
        throw encodingFailure
      }
    case let value as CitizenQRReview: return ["resource": own(owner, value), "document": try wire(value.document), "palletName": value.palletName, "callName": value.callName, "callArguments": value.callArguments]
    case let value as CitizenQRTransport: return ["resource": own(owner, value), "profile": try wire(value.profile)]
    default: return try wire(value)
    }
  }
  // 钱包读取诊断只输出固定字段名、错误码和已知原因，不输出返回值或任意错误正文。
  private func walletReadFailure(_ error: Error, method: String, step: String) {
    let known: [String: String] = [
      "钱包检查资源不能接纳": "resource:inspection_admission",
      "SDK is closing": "resource:closing",
      "CitizenSDK request queue is full": "request:queue_full",
      "a CitizenSDK callback, subscription, or lifecycle transition is in progress": "request:transition_busy",
      "Core wallet state descriptor is inconsistent": "accounts:catalog_descriptor",
      "Core wallet state account is inconsistent": "accounts:account_descriptor",
      "Core wallet state account index exceeds the limit": "accounts.accountIndex:index_limit",
      "Core wallet state account ID is duplicated": "accounts.accountId:duplicate",
      "Core wallet state cold wallet index is duplicated": "accounts.walletIndex:duplicate_cold_index",
      "Core wallet state hot account index appears more than twice": "accounts.accountIndex:hot_index_count",
      "Core wallet state default account differs from the first account": "defaultAccountId:first_account_mismatch",
      "Core wallet state profile descriptor is invalid": "hotProfile:profile_descriptor",
      "Core wallet state hot profile closure drifted": "hotProfile:profile_accounts",
      "Core exposes hot wallet accounts without a profile": "hotProfile:profile_missing",
      "wallet name size is invalid": "hotProfile.walletName:invalid_length",
      "诊断数量越界": "diagnostics:count",
      "诊断事实不一致": "diagnostics:descriptor",
      "诊断名称无效": "diagnostics:invalid_name",
      "清理账户目标顺序或唯一性无效": "diagnostics:cleanup_order",
      "wallet initialization facts disagree with the catalog": "initializationState:catalog_flags",
      "wallet selection is outside the catalog": "activeWalletIndex:selection",
      "删除回执与钱包目录不一致": "removedAccountIds:catalog_mismatch",
      "Unknown SDK public value": "result:unsupported_type",
      "Unnamed SDK public field": "result:unsupported_field",
      "integrity: SQLite resource operation failed": "storage:sqlite_operation",
      "integrity: SQLite job was not executed": "storage:sqlite_job",
      "integrity: public database schema version differs": "storage:schema_version",
      "integrity: public database object set differs": "storage:schema_objects",
      "integrity: public database schema differs": "storage:schema_definition",
      "integrity: host wallet profile load failed": "hotProfile:host_wallet_load",
      "integrity: host encrypted blob load failed": "storage:host_secret_load",
      "integrity: wallet profile revision disagrees with its typed payload": "revision:wallet_revision",
      "integrity: host record corruption digest does not match": "storage:record_digest",
      "integrity: host record belongs to a different typed store": "storage:record_domain",
      "integrity: persisted wallet state is invalid": "storage:wallet_state",
      "integrity: persisted wallet profile is invalid": "hotProfile:wallet_profile",
    ]
    let sdk = error as? CitizenSDKError
    let detail = (sdk.flatMap { known[$0.message] } ?? "unknown:unclassified").split(separator: ":")
    NSLog("[CitizenWalletRead] step=\(step) result=error field=\(detail[0]) reason=\(detail[1]) code=\(sdk?.code.rawValue ?? CitizenSDKErrorCode.invalidArgument.rawValue) stage=\(sdk?.stage.rawValue ?? 0) method=\(method)")
  }
  private func operation<T>(_ owner: String, _ request: String, _ operation: CitizenSDKOperation<T>, walletRead: String?) {
    let key = owner + ":" + request
    cancellations[key] = operation.cancel
    Task { @MainActor in
      var step = "sdk_result"
      do {
        let value = try await operation.value()
        cancellations.removeValue(forKey: key)
        if let walletRead { NSLog("[CitizenWalletRead] step=sdk_result result=ok method=\(walletRead)") }
        step = "swift_encode"
        let payload = try pack(owner, value)
        if let walletRead { NSLog("[CitizenWalletRead] step=swift_encode result=ok method=\(walletRead)") }
        var details: [String: Any] = ["request": request, "value": payload]
        if walletRead != nil { details["point"] = "SWIFT_ENCODE" }
        emit(owner, "operation", details)
      } catch {
        cancellations.removeValue(forKey: key)
        if let walletRead { walletReadFailure(error, method: walletRead, step: step) }
        let failure = failure(error)
        var details: [String: Any] = [
          "code": failure.code.replacingOccurrences(of: "citizensdk.", with: ""),
          "message": failure.message ?? "SDK operation failed",
          "stage": (failure.details as? [String: Any])?["stage"] ?? "teardown",
        ]
        if walletRead != nil { details["point"] = step == "swift_encode" ? "SWIFT_ENCODE" : "SDK_RESULT" }
        emit(owner, "operation", ["request": request, "error": details])
      }
    }
  }
  private func accept<T>(_ owner: String, _ a: [String: Any], _ value: CitizenSDKOperation<T>) throws -> Any {
    let request = try text(a, "request")
    operation(owner, request, value, walletRead: nil)
    return request
  }
  private func acceptWalletRead<T>(
    _ owner: String, _ a: [String: Any], method: String,
    _ start: () throws -> CitizenSDKOperation<T>
  ) throws -> Any {
    let request = try text(a, "request")
    let value: CitizenSDKOperation<T>
    do { value = try start() }
    catch { walletReadFailure(error, method: method, step: "sdk_admission"); throw error }
    NSLog("[CitizenWalletRead] step=sdk_admission result=ok method=\(method)")
    operation(owner, request, value, walletRead: method)
    return request
  }
  private func config(_ country: String) throws -> (Data, [String: Any]) {
    guard country.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil else { throw CitizenSDKError(.invalidArgument, "Invalid country") }
    let bundle = Bundle(for: CitizenSdk.self)
    guard let url = bundle.url(forResource: "citizenchain-" + country.lowercased(), withExtension: "json", subdirectory: "chains") else { throw CitizenSDKError(.notFound, "SDK country asset missing") }
    let bytes = try Data(contentsOf: url)
    guard let spec = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], let properties = spec["properties"] as? [String: Any] else { throw CitizenSDKError(.integrity, "SDK country asset invalid") }
    return (bytes, properties.merging(["id": spec["id"]!, "name": spec["name"]!, "chainId": spec["id"]!, "protocolId": spec["protocolId"]!]) { _, new in new })
  }
  private func dispatch(_ method: String, _ a: [String: Any]) async throws -> Any? {
    if method == "catalog" {
      let bundle = Bundle(for: CitizenSdk.self)
      guard let urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: "chains") else { throw CitizenSDKError(.notFound, "SDK countries missing") }
      let fields: Set<String> = ["id", "name", "chainId", "protocolId", "countryCode", "countryName", "genesisHash", "cc58Format", "tokenSymbol", "tokenDecimals", "enabled", "status"]
      let countries = try urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url -> [String: Any] in
        let code = String(url.deletingPathExtension().lastPathComponent.suffix(2)).uppercased()
        return ["countryCode": code, "info": try config(code).1.filter { fields.contains($0.key) }]
      }
      return ["defaultAccountDerivation": try CitizenSdk.defaultAccountDerivation().rawValue, "countries": countries]
    }
    if method == "prepareNetwork" {
      let code = try text(a, "countryCode"), modules = CitizenSDKModules(rawValue: UInt32(try number(a, "modules")))
      let network = try CitizenSdk.prepareNetwork(countryCode: code, modules: modules)
      return ["countryCode": code, "configurationData": FlutterStandardTypedData(bytes: network.configurationData), "info": try config(code).1]
    }
    if method == "verify" { return try CitizenSdk.verify(accountID: data(a, "accountId"), signature: data(a, "signature"), message: data(a, "message")) }
    if method == "encodeSigningPayload" { return FlutterStandardTypedData(bytes: try CitizenSdk.encodePayload(payload(a))) }
    let owner = try text(a, "session")
    if method == "open" {
      let modules = CitizenSDKModules(rawValue: UInt32(try number(a, "modules")))
      let selected = modules == .qr ? nil : try CitizenSdk.prepareNetwork(countryCode: text(a, "countryCode"), modules: modules)
      let root = (a["storageRoot"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
      let sdk = try await Task.detached { try CitizenSdk.open(modules: modules, network: selected, storageRoot: root) }.value
      sessions[owner] = sdk
      try sdk.setEventHandler { [weak self] event in Task { @MainActor in guard let self else {return}; do {try self.event(owner, event)} catch {self.sink?(self.failure(error))} } }
      return [
        "storageScope": sdk.storageScope,
        "lifecycle": try wire(sdk.lifecycle),
        "chainDiagnostics": ProcessInfo.processInfo.environment["CITIZENSDK_TRANSACTION_DIAGNOSTICS"] == "1",
      ]
    }
    guard let sdk = sessions[owner] else { throw CitizenSDKError(.invalidHandle, "App SDK session closed") }
    if method == "operation" {
      switch try text(a, "name") {
      case "getWalletState":
        return try acceptWalletRead(owner, a, method: "getWalletState") { try sdk.walletState() }
      case "inspectWallets":
        return try acceptWalletRead(owner, a, method: "inspectWallets") { try sdk.inspectWallets() }
      case "prepareWalletCreation": return try accept(owner, a, sdk.prepareCreation(wordCount: UInt32(number(a, "wordCount")), password: text(a, "password")))
      case "importWallet": return try accept(owner, a, sdk.importWallet(mnemonic: text(a, "mnemonic"), password: text(a, "password")))
      case "addAccounts": return try accept(owner, a, sdk.addAccounts(mnemonic: text(a, "mnemonic"), password: text(a, "password"), indices: (a["indices"] as! [NSNumber]).map(\.uint32Value), derivation: CitizenAccountDerivation(rawValue: UInt32(number(a, "derivation")))!))
      case "addNextAccount": return try accept(owner, a, sdk.addNextAccount(mnemonic: text(a, "mnemonic"), password: text(a, "password"), derivation: CitizenAccountDerivation(rawValue: UInt32(number(a, "derivation")))!))
      case "importColdAccount":
        let account = try text(a, "account"), name = try text(a, "nameValue")
        return try accept(owner, a, account.hasPrefix("0x") ? sdk.importColdAccount(accountID: hex(account), name: name) : sdk.importColdAccount(cc58Address: account, name: name))
      case "setActiveAccount": return try accept(owner, a, sdk.setActiveWalletAccount(accountID: hex(text(a, "accountId"))))
      case "setActiveWallet": return try accept(owner, a, sdk.setActiveWallet(expectedRevision: number(a, "revision"), walletIndex: UInt32(number(a, "walletIndex"))))
      case "renameWallet": return try accept(owner, a, sdk.renameWallet(expectedRevision: number(a, "revision"), walletIndex: UInt32(number(a, "walletIndex")), name: text(a, "nameValue")))
      case "renameAccount": return try accept(owner, a, sdk.renameAccount(accountID: hex(text(a, "accountId")), name: text(a, "nameValue")))
      case "deleteAccount": return try accept(owner, a, sdk.deleteAccount(accountID: hex(text(a, "accountId"))))
      case "deleteWallet": return try accept(owner, a, sdk.deleteWallet())
      case "signAndDeleteWallet": return try accept(owner, a, sdk.signAndDeleteWallet())
      case "reconcileCleanup": return try accept(owner, a, sdk.reconcileWalletCleanup())
      case "reorderAccounts": return try accept(owner, a, sdk.reorderWalletAccounts(expectedRevision: number(a, "revision"), accountIDs: (a["accountIds"] as! [String]).map(hex)))
      case "sign": return try accept(owner, a, sdk.sign(accountID: hex(text(a, "accountId")), message: data(a, "message")))
      case "beginSigning":
        let transform: CitizenSigningTransform
        switch try text(a, "transform") { case "raw": transform = .raw; case "substrateSigningPayload": transform = .substrateSigningPayload; case "blake2Domain": transform = .blake2Domain; default: throw CitizenSDKError(.invalidArgument, "Invalid transform") }
        return try accept(owner, a, sdk.beginSigning(CitizenSigningIntent(accountID: hex(text(a, "accountId")), payload: data(a, "payload"), transform: transform, domain: data(a, "domain"), externalSignerTransport: a["transport"] is String ? .qrV1 : nil, opaqueAction: UInt16(number(a, "opaqueAction")), ttlSeconds: number(a, "ttlSeconds"))))
      case "consumeExternalSignature": return try accept(owner, a, sdk.consumeExternalSignature(sessionID: text(a, "signingSession"), response: text(a, "response")))
      case "commitWallet": return try accept(owner, a, resource(owner, text(a, "resource"), CitizenSDKPreparedWallet.self).commit())
      case "repairHot": return try accept(owner, a, resource(owner, text(a, "resource"), CitizenWalletInspection.self).repairHot(walletIndex: UInt32(number(a, "walletIndex"))))
      case "diagnosticRename": return try accept(owner, a, resource(owner, text(a, "resource"), CitizenWalletInspection.self).rename(walletIndex: UInt32(number(a, "walletIndex")), name: text(a, "nameValue")))
      case "diagnosticDelete": return try accept(owner, a, resource(owner, text(a, "resource"), CitizenWalletInspection.self).delete(walletIndex: UInt32(number(a, "walletIndex"))))
      case "reviewQrRequest": return try accept(owner, a, sdk.reviewQrRequest(text(a, "text")))
      case "signQrRequest": return try accept(owner, a, sdk.signQrRequest(resource(owner, text(a, "resource"), CitizenQRReview.self)))
      default: throw CitizenSDKError(.invalidArgument, "Unknown App SDK operation")
      }
    }
    switch method {
    case "cancelOperation": return try cancellations[owner + ":" + text(a, "request")]?() ?? false
    case "setWalletPrompt": try sdk.setWalletPrompt(addAccounts: text(a, "addAccounts"), authorize: text(a, "authorize"), cancel: text(a, "cancel")); return nil
    case "start": try await sdk.start(); return nil
    case "stop": try await sdk.stop(); return nil
    case "getCapabilities": return try wire(sdk.capabilities())
    case "getGenesisHash": return try wire(sdk.genesisHash())
    case "getFinalizedHead": return try wire(await sdk.finalizedHead())
    case "getBestHead": return try wire(await sdk.bestHead())
    case "getSyncStatus":
      guard let request = a["diagnosticRequestId"] as? Int64 else {
        return try wire(await sdk.syncStatus())
      }
      func logStatus(_ stage: String, _ fields: String = "") {
        let now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        NSLog("CITIZENSDK_CHAIN_DIAG at_us=\(now) stage=\(stage) request_id=\(request) \(fields)")
      }
      logStatus("native_read_start")
      do {
        let status = try await sdk.syncStatus()
        let response = try wire(status)
        logStatus("native_read_end", "result=success usable=\(status.isUsable)")
        return response
      } catch {
        logStatus("native_read_end", "result=failed")
        throw error
      }
    case "getFinalizedBlockAt": return try wire(await sdk.finalizedBlock(at: number(a, "number")))
    case "resolveFinalizedBlock": return try wire(await sdk.resolveFinalizedBlock(hash: data(a, "hash"), number: number(a, "number")))
    case "getBlockHeader": return try wire(await sdk.blockHeader(block(a)))
    case "getBlockBody": return try wire(await sdk.blockBody(block(a)))
    case "getRuntimeContext": return try wire(await sdk.runtimeContext(block(a)))
    case "getStorage": return try wire(await sdk.storage(block(a), key: data(a, "key")))
    case "getStorageBatch": return try wire(await sdk.storageBatch(block(a), keys: (a["keys"] as! [FlutterStandardTypedData]).map(\.data)))
    case "getStorageKeysPaged": return try wire(await sdk.storageKeysPaged(block(a), prefix: data(a, "prefix"), startKey: (a["startKey"] as? FlutterStandardTypedData)?.data, limit: UInt32(number(a, "limit"))))
    case "callRuntimeApi": return try wire(await sdk.callRuntimeAPI(block(a), method: text(a, "method"), arguments: data(a, "arguments")))
    case "getSystemEvents": return try wire(await sdk.systemEvents(block(a)))
    case "getAccountBalance": return try wire(await sdk.accountBalance(accountID: hex(text(a, "accountId"))))
    case "getAccountBalances": return try wire(await sdk.accountBalances(accountIDs: (a["accountIds"] as! [String]).map(hex)))
    case "getAccountNonce": return try wire(await sdk.accountNonce(accountID: hex(text(a, "accountId"))))
    case "getFeeSnapshot": return try wire(await sdk.estimateFee(amountFen: CitizenU128(text(a, "amountFen"))))
    case "exportState": return try wire(await sdk.exportState())
    case "importState": let value = a["state"] as! [String: Any]; try await sdk.importState(CitizenChainState(formatVersion: UInt32(number(value, "formatVersion")), finalized: block(["block": value["finalized"]!]), database: data(value, "database"))); return nil
    case "previewOnchainTransfer": return try wire(await sdk.previewOnchainTransfer(data(a, "request")))
    case "confirmOnchainTransfer": return try wire(await sdk.confirmOnchainTransfer(data(a, "request")))
    case "cancelOnchainTransfer": try await sdk.cancelOnchainTransfer(data(a, "request")); return nil
    case "getOnchainTransferRecord": return try wire(await sdk.getOnchainTransferRecord(data(a, "request")))
    case "prepareTransaction": return try wire(await sdk.prepareTransaction(sourceAccountID: data(a, "sourceAccountId"), callData: data(a, "callData")))
    case "cancelPreparedTransaction": try sdk.cancelPreparedTransaction(preparationID: text(a, "preparationId")); return nil
    case "reviewOffbankPay":
      return String(decoding: try await sdk.reviewOffbankPay(genesisHash: text(a, "genesisHash"),
        wallet: text(a, "wallet"), offbankCid: text(a, "offbankCid"), recipientOffbankCid: text(a, "recipientOffbankCid"),
        recipientAccountId: text(a, "recipientAccountId"), amount: text(a, "amount"), maxFee: text(a, "maxFee"),
        requestId: text(a, "requestId"), validUntilMs: number(a, "validUntilMs")), as: UTF8.self)
    case "reviewMandate":
      guard let action = Int(exactly: try number(a, "action")) else {
        throw CitizenSDKError(.invalidArgument, "资金动作编号越界")
      }
      let terms = a["terms"] == nil ? nil : Data(try text(a, "terms").utf8)
      return String(decoding: try await sdk.reviewMandate(genesisHash: text(a, "genesisHash"),
        action: action, wallet: text(a, "wallet"), offbankCid: text(a, "offbankCid"),
        authorizationId: text(a, "authorizationId"), validUntilMs: number(a, "validUntilMs"), terms: terms), as: UTF8.self)
    case "getOffbankAccount": return String(decoding: try await sdk.getOffbankAccount(genesisHash: text(a, "genesisHash"), offbankCid: text(a, "offbankCid"), wallet: text(a, "wallet")), as: UTF8.self)
    case "prepareOffbankOpen": return try wire(await sdk.prepareOffbankOpen(genesisHash: text(a, "genesisHash"), offbankCid: text(a, "offbankCid"), wallet: text(a, "wallet"), amount: text(a, "amount")))
    case "prepareOffbankDeposit": return try wire(await sdk.prepareOffbankDeposit(genesisHash: text(a, "genesisHash"), offbankCid: text(a, "offbankCid"), wallet: text(a, "wallet"), amount: text(a, "amount")))
    case "prepareOffbankWithdraw": return try wire(await sdk.prepareOffbankWithdraw(genesisHash: text(a, "genesisHash"), offbankCid: text(a, "offbankCid"), wallet: text(a, "wallet"), amount: text(a, "amount"), approval: text(a, "approval")))
    case "prepareOffbankClose": return try wire(await sdk.prepareOffbankClose(genesisHash: text(a, "genesisHash"), offbankCid: text(a, "offbankCid"), wallet: text(a, "wallet"), approval: text(a, "approval")))
    case "prepareCitizenPayOnce":
      let genesis = try text(a, "genesisHash")
      let payer = try text(a, "payer")
      guard let kind = try CitizenSdk.CitizenPayRecipientKind(rawValue: text(a, "recipientKind")) else {
        throw CitizenSDKError(.invalidArgument, "Invalid payment recipient kind")
      }
      let subject = try CitizenSdk.CitizenPayRecipientSubject(kind: kind, cid: text(a, "recipientCid"))
      let terms = try CitizenSdk.CitizenPayTerms(payer: payer, recipient: text(a, "recipient"),
        recipientSubject: subject, amount: text(a, "amount"), authorizationId: text(a, "authorizationId"),
        validUntilMs: number(a, "validUntilMs"))
      return try wire(await sdk.prepareCitizenPayOnce(genesisHash: genesis, signer: payer, terms: terms))
    case "executePreparedTransaction": return try wire(await sdk.executePreparedTransaction(preparationID: text(a, "preparationId")))
    case "consumePreparedTransactionQrResponse": return try wire(await sdk.consumePreparedTransactionQrResponse(executionID: text(a, "executionId"), response: text(a, "response")))
    case "cancelPreparedTransactionExecution": try sdk.cancelPreparedTransactionExecution(executionID: text(a, "executionId")); return nil
    case "getTransactionHistory": return try wire(await sdk.getTransactionHistory(beforeExecutionID: a["beforeExecutionId"] as? String, limit: UInt32(number(a, "limit"))))
    case "syncTransactionHistory": return try wire(await sdk.syncTransactionHistory())
    case "validatePassword": return try wire(sdk.validatePassword(text(a, "password")))
    case "validateMnemonic": return try wire(sdk.validateMnemonic(text(a, "mnemonic"), wordCount: UInt32(number(a, "wordCount"))))
    case "wordSuggestions": return try sdk.wordSuggestions(text(a, "prefix"))
    case "cancelSigning": return try sdk.cancelSigning(sessionID: text(a, "signingSession"))
    case "encodeAccountId": return try sdk.qrEncodeAccountID(hex(text(a, "accountId")))
    case "offbankRequest":
      let request = try text(a, "request")
      return try await Task.detached { try CitizenSdk.offbankRequest(request) }.value
    case "parseQr": return try wire(sdk.qrParse(text(a, "text")))
    case "parseForPurpose": return try wire(sdk.parseForPurpose(text(a, "text"), purpose: CitizenQRScanPurpose(rawValue: UInt8(number(a, "purpose")))!))
    case "encodeDocument": return try wire(sdk.qrEncodeDocument(content(a)))
    case "qrEncoder": return try pack(owner, sdk.qrEncoder(text(a, "text")))
    case "qrDecoder": return try pack(owner, sdk.qrDecoder())
    case "transportNext": return try wire(resource(owner, text(a, "resource"), CitizenQRTransport.self).next(a["text"] as? String ?? ""))
    case "encodeQr": return try wire(sdk.qrEncode(text(a, "text"), scale: UInt32(number(a, "scale"))))
    case "decodeImage": return try wire(sdk.decodeImage(data(a, "bytes"), purpose: CitizenQRScanPurpose(rawValue: UInt8(number(a, "purpose")))!))
    case "resetQrScan": try sdk.resetQrScan(); return nil
    case "prepareAccountAuthorization": return try wire(sdk.qrPrepareAccountAuthorization(action: UInt32(number(a, "action")), payload: data(a, "payload"), accountID: text(a, "accountId")))
    case "createQrSignRequest": return try wire(sdk.qrParse(sdk.qrCreateSignRequest(action: UInt16(number(a, "action")), signerAccountID: data(a, "accountId"), reviewPayload: data(a, "payload"), ttlSeconds: number(a, "ttlSeconds"))))
    case "validateQrSignResponse": try sdk.qrValidateSignResponse(sessionID: text(a, "signingSession"), response: text(a, "response")); return nil
    case "consumeQrSignResponse": return try wire(sdk.qrConsumeSignResponse(text(a, "response")))
    case "cancelQrSignRequest": return try sdk.qrCancelSignRequest(text(a, "requestId"))
    case "recoveryPhrase": let phrase = try resource(owner, text(a, "resource"), CitizenSDKPreparedWallet.self).recoveryPhrase(); return ["resource": own(owner, phrase), "bytes": FlutterStandardTypedData(bytes: try phrase.bytes)]
    case "privateKeyReveal": return try wire(await resource(owner, text(a, "resource"), CitizenSDKPrivateKey.self).reveal())
    case "openPrivateKey":
      let key = try await sdk.openPrivateKey(accountID: hex(text(a, "accountId"))), id = own(owner, key)
      Task { @MainActor in do {try await key.closed; retire(owner, id); emit(owner, "privateKeyClosed", ["resource": id])} catch {sink?(failure(error))} }
      return ["resource": id]
    case "openCapture": return try await openCapture(owner, sdk, a)
    case "pauseCapture": try await resource(owner, text(a, "resource"), CitizenSDKQrCapture.self).pause(); return nil
    case "resumeCapture": try await resource(owner, text(a, "resource"), CitizenSDKQrCapture.self).resume(); return nil
    case "setTorch": try await resource(owner, text(a, "resource"), CitizenSDKQrCapture.self).setTorch(a["enabled"] as! Bool); return nil
    case "closeResource": try await closeResource(owner, text(a, "resource")); return nil
    case "close":
      for id in owners.keys.filter({ owners[$0] == owner }) { try await closeResource(owner, id) }
      if sdk.lifecycle == .running { try await sdk.stop() }
      try sdk.close(); sessions.removeValue(forKey: owner); closed = closed.filter { $0.value != owner }; return nil
    default: throw CitizenSDKError(.invalidArgument, "Unknown App SDK method")
    }
  }
  private func retire(_ owner: String, _ id: String) {
    guard owners[id] == owner else { return }
    resources.removeValue(forKey: id); owners.removeValue(forKey: id); closed[id] = owner
    if let texture = cameraTextures.removeValue(forKey: id) { textures.unregisterTexture(texture.0) }
  }
  private func closeResource(_ owner: String, _ id: String) async throws {
    if closed[id] == owner { return }
    guard owners[id] == owner, let value = resources[id] else { throw CitizenSDKError(.invalidHandle, "App SDK resource missing") }
    switch value {
    case let value as CitizenSDKQrCapture: try await value.close()
    case let value as CitizenSDKPrivateKey: try await value.close()
    case let value as CitizenQRTransport: value.close()
    case let value as CitizenSDKPreparedWallet: try value.release()
    case let value as CitizenSDKRecoveryPhrase: value.release()
    case let value as CitizenWalletInspection: try value.release()
    case let value as CitizenQRReview: try value.release()
    default: throw CitizenSDKError(.invalidHandle, "Unknown resource")
    }
    retire(owner, id)
  }
  private func openCapture(_ owner: String, _ sdk: CitizenSdk, _ a: [String: Any]) async throws -> Any {
    let id = UUID().uuidString
    guard let purpose = CitizenQRScanPurpose(rawValue: UInt8(try number(a, "purpose"))) else { throw CitizenSDKError(.invalidArgument, "Invalid purpose") }
    let listener = CitizenSDKQrCapture.Listener(result: { [weak self] result in Task { @MainActor in guard let self else { return }; do {self.emit(owner, "capture", ["resource": id, "result": try self.wire(result)])} catch {self.sink?(self.failure(error))} } }, error: { [weak self] error in Task { @MainActor in self?.emit(owner, "capture", ["resource": id, "error": ["code": String(error.code.rawValue), "message": error.message, "stage": String(describing: error.stage)]]) } }, frame: { [weak self] frame in Task { @MainActor in guard let self else { return }; do {self.emit(owner, "capture", ["resource": id, "preview": try self.wire(frame)])} catch {self.sink?(self.failure(error))}; if let texture = self.cameraTextures[id] { self.textures.textureFrameAvailable(texture.0) } } }, closed: { [weak self] in Task { @MainActor in self?.retire(owner, id); self?.emit(owner, "capture", ["resource": id, "closed": true]) } }, progress: { [weak self] progress in Task { @MainActor in self?.emit(owner, "capture", ["resource": id, "progress": progress]) } })
    owners[id] = owner
    let capture: CitizenSDKQrCapture
    do { capture = try await sdk.openCapture(purpose: purpose, listener: listener) } catch {retire(owner,id);throw error}
    guard closed[id] != owner else {throw CitizenSDKError(.cancelled,"Capture closed before admission")}
    let texture = CitizenAppSdkTexture(capture), textureID = textures.register(texture)
    resources[id] = capture; owners[id] = owner; cameraTextures[id] = (textureID, texture)
    return ["resource": id, "textureId": textureID, "preview": try wire(capture.preview)]
  }
  private func payload(_ a: [String: Any]) throws -> CitizenSigningPayload {
    guard let fields = try JSONSerialization.jsonObject(with: Data(text(a, "fieldsJson").utf8)) as? [String: Any] else { throw CitizenSDKError(.invalidArgument, "Invalid payload fields") }
    switch try number(a, "kind") {
    case 1: return try .message(opTag: UInt8(number(fields, "op_tag")), scalePayload: data(a, "bytes"))
    case 2: return try .binaryPrefix(opTag: UInt8(number(fields, "op_tag")))
    case 3: return try .roleAccess(cidNumber: text(fields, "cid_number"), institutionCode: hex(text(fields, "institution_code")), kind: UInt8(number(fields, "kind")), signerPublicKey: hex(text(fields, "signer_public_key")), timestamp: number(fields, "timestamp"), nonce: hex(text(fields, "nonce")))
    case 5: guard let value = String(data: try data(a, "bytes"), encoding: .utf8) else { throw CitizenSDKError(.invalidArgument, "Invalid UTF8") }; return try .scaleString(value)
    case 6: return try .u64Le(number(fields, "value"))
    default: throw CitizenSDKError(.invalidArgument, "Unknown payload")
    }
  }
  private func content(_ a: [String: Any]) throws -> CitizenQRContent {
    guard let p = try JSONSerialization.jsonObject(with: Data(text(a, "input").utf8)) as? [String: Any] else { throw CitizenSDKError(.invalidArgument, "Invalid QR input") }
    switch try number(p, "kind") {
    case 1: return try .signRequest(action: UInt16(number(p, "action")), signerAccountID: p["signer_account_id"] as? String, reviewPayload: hex(text(p, "review_payload")), expiresAt: number(p, "expires_at"), requestID: p["request_id"] as? String, requestIDPrefix: p["request_id_prefix"] as? String ?? "")
    case 2: return try .signResponse(requestID: text(p, "request_id"), expiresAt: number(p, "expires_at"), signerAccountID: text(p, "signer_account_id"), signature: hex(text(p, "signature")), currentAccountID: p["current_account_id"] as? String, currentAccountSignature: (p["current_account_signature"] as? String).map(hex))
    case 3: return try .userContact(cidNumber: text(p, "cid_number"), chainID: text(p, "chain_id"), genesisHash: text(p, "genesis_hash"))
    case 4: return try .userTransfer(requestID: text(p, "request_id"), expiresAt: number(p, "expires_at"), accountID: text(p, "account_id"), amount: text(p, "amount"), symbol: text(p, "symbol"), memo: text(p, "memo"), offbankCIDNumber: text(p, "offbank_cid_number"))
    default: throw CitizenSDKError(.invalidArgument, "Unknown QR content")
    }
  }
  private func wire(_ value: Any?) throws -> Any {
    guard let value else { return NSNull() }
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .optional { return try wire(mirror.children.first?.value) }
    switch value {
    case is NSNull: return NSNull()
    case let value as Data: return FlutterStandardTypedData(bytes: value)
    case let value as CitizenU128: return value.decimal
    case let value as CitizenSignature: return FlutterStandardTypedData(bytes: value.bytes)
    case let value as String: return value
    case let value as Bool: return value
    case let value as UInt64: return String(value)
    case let value as UInt32: return Int(value)
    case let value as UInt16: return Int(value)
    case let value as UInt8: return Int(value)
    case let value as Int: return value
    case let value as [Any]: return try value.map(wire)
    case let value as [String: Any]: return try value.mapValues(wire)
    case let value as CitizenQRSigned: return try wire(value.document)
    case let value as CitizenTransactionExecution:
      switch value { case .completed(let result): return try wire(result); case .externalSigningPending(let result): return try wire(result) }
    case let value as CitizenSigningOutcome: return try signingOutcomeMessage(value)
    case let value as CitizenQRAuthorization:
      return try wire(["reason": value.reason, "genesisHash": value.genesisHash as Any,
        "cidNumber": value.cidNumber as Any, "currentAccountId": value.currentAccountID as Any,
        "slot": value.slot.map(Int.init) as Any, "walletAccounts": value.walletAccounts as Any,
        "newAccountId": value.newAccountID as Any, "expiresAt": value.expiresAt.map(String.init) as Any,
        "materializedPayload": value.materializedPayload as Any] as [String: Any])
    case let value as CitizenQRDocument:
      var result: [String: Any] = ["kind": value.kind, "canonicalText": value.canonicalText, "algorithmHint": value.algorithmHint as Any, "currentAccountId": value.currentAccountID as Any, "currentAccountSignature": value.currentAccountSignature as Any, "signRequest": value.signRequest as Any]
      switch value.content {
      case .signRequest(let id, let expires, let action, let signer, let payload): result.merge(["requestId": id, "expiresAt": expires, "action": action, "signerAccountId": signer as Any, "reviewPayload": payload]) { _, new in new }
      case .signResponse(let id, let expires, let signer, let signature): result.merge(["requestId": id, "expiresAt": expires, "signerAccountId": signer, "signature": signature]) { _, new in new }
      case .accountID(let id): result["accountId"] = id
      case .payAccount(let genesis, let cid, let account, let kind): result.merge(["genesisHash": genesis, "cidNumber": cid, "accountId": account, "recipientKind": kind]) { _, new in new }
      case .userContact(let cid, let chain, let genesis): result.merge(["cidNumber": cid, "chainId": chain, "genesisHash": genesis]) { _, new in new }
      case .userTransfer(let id, let expires, let account, let amount, let symbol, let memo, let offbank): result.merge(["requestId": id, "expiresAt": expires, "accountId": account, "amount": amount, "symbol": symbol, "memo": memo, "offbankCidNumber": offbank]) { _, new in new }
      }
      return try result.mapValues(wire)
    default: break
    }
    let name = String(describing: type(of: value))
    let enums: Set<String> = ["CitizenSDKLifecycle", "CitizenFinality", "CitizenCapabilityName", "CitizenCapabilityReason", "CitizenWalletOrigin", "CitizenWalletSignMode", "CitizenWalletInputReason", "CitizenQRScanPurpose", "CitizenQRAuthorizationReason", "CitizenTransactionResolution", "CitizenTransactionHistoryStatus", "CitizenExecutionStatus"]
    if enums.contains(name) { return String(describing: value).replacingOccurrences(of: "ID", with: "Id") }
    let types: Set<String> = ["CitizenBlockRef", "CitizenChainSyncStatus", "CitizenBlockHeader", "CitizenBlockBody", "CitizenRuntimeContext", "CitizenChainState", "CitizenCapabilityStatus", "CitizenSDKCapabilities", "CitizenAccountBalance", "CitizenAccountNonce", "CitizenFeeSnapshot", "CitizenFeeEstimate", "CitizenWalletAccount", "CitizenWalletProfile", "CitizenWalletStateAccount", "CitizenWalletCleanupTargets", "CitizenWalletDiagnostic", "CitizenWalletState", "CitizenPreparedTransaction", "CitizenTransactionExternalSigningPending", "CitizenTransactionExecutionCompleted", "CitizenTransactionHistoryRecord", "CitizenTransactionHistoryPage", "CitizenWalletInputValidation", "CitizenQRScanResult", "CitizenQRPreview", "Profile", "Frame", "CitizenQRImage", "CitizenExecution"]
    guard types.contains(name) else { throw CitizenSDKError(.integrity, "Unknown SDK public value") }
    // 白名单只包含上述公开值类型；不反射受控资源或秘密对象。
    var result: [String: Any] = [:]
    for child in mirror.children {
      guard let label = child.label, !label.hasPrefix("_") else { throw CitizenSDKError(.integrity, "Unnamed SDK public field") }
      let key = label.replacingOccurrences(of: "IDs", with: "Ids").replacingOccurrences(of: "ID", with: "Id")
      do { result[key] = try wire(child.value) }
      catch {
        let walletFields = ["revision", "hotProfile", "accounts", "initializationState", "cleanupPending",
                            "activeWalletIndex", "removedAccountIds", "diagnostics", "walletName",
                            "origin", "walletIndex", "createdAtMillis", "masterAccountId", "activeAccountId",
                            "index", "accountId", "cc58Address", "name", "active", "signMode",
                            "accountIndex", "isDefault", "diagnosticReason", "cleanupTargets",
                            "accountIds", "deleteWalletWideKey"]
        if name.hasPrefix("CitizenWallet"), walletFields.contains(key) {
          NSLog("[CitizenWalletRead] step=swift_encode_field result=error field=\(key) reason=invalid_projection")
        }
        throw error
      }
    }
    return result
  }
}

// 签名结果仅交付两端约定的公开字段。
func signingOutcomeMessage(_ outcome: CitizenSigningOutcome) throws -> [String: Any] {
  switch outcome {
  case .completed(let account, let hash, let signature):
    return completedSigningMessage(account: account, hash: hash, signature: signature.bytes)
  case .externalPending(let account, let hash, let transport, let expires, let session, let request):
    let transportName: String
    switch transport {
    case .qrV1: transportName = "qrV1"
    @unknown default: throw CitizenSDKError(.integrity, "Unknown signing transport")
    }
    return [
      "accountId": FlutterStandardTypedData(bytes: account),
      "payloadHash": FlutterStandardTypedData(bytes: hash),
      "transport": transportName,
      "expiresAt": String(expires),
      "sessionId": session,
      "transportRequest": request,
    ]
  }
}

func completedSigningMessage(account: Data, hash: Data, signature: Data) -> [String: Any] {
  [
    "accountId": FlutterStandardTypedData(bytes: account),
    "payloadHash": FlutterStandardTypedData(bytes: hash),
    "signature": FlutterStandardTypedData(bytes: signature),
  ]
}

private final class CitizenAppSdkTexture: NSObject, FlutterTexture {
  private let capture: CitizenSDKQrCapture
  init(_ capture: CitizenSDKQrCapture) { self.capture = capture }
  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? { capture.copyPixelBuffer().map(Unmanaged.passRetained) }
}
