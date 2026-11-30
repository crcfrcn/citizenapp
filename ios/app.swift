// 应用启动、系统通道、受保护记录及生命周期。 / Application startup, system channel, protected record and lifecycle.

// 装配iOS原生通道，处理推送、屏幕保护、网络变化和钱包回跳及后台任务。 / Assemble iOS native channels to handle push, screen protection, network changes, wallet bounce and background tasks.

import Flutter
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
  private var systemProtectedDataChannel: SystemProtectedDataChannel?
  private var securityChannel: FlutterMethodChannel?
  private var networkChannel: FlutterEventChannel?
  private let networkChanges = NetworkChanges()
  private var permissionsChannel: FlutterMethodChannel?
  private var chatNotificationsChannel: FlutterMethodChannel?
  private var chatMediaChannel: ChatMediaChannel?
  private var chatStorageChannel: ChatStorageChannel?
  private var squareMediaChannel: SquareMediaChannel?
  private var updateChannel: FlutterMethodChannel?
  private var walletBackgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var walletBackgroundOrders = Set<String>()
  private var emergencyWipeBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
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
                let orderId = args["order_id"] as? String,
                orderId.range(of: #"^top_[0-9a-f]{32}$"#, options: .regularExpression) != nil
          else { throw CocoaError(.coderInvalidValue) }
          if call.method == "hold" {
            result(self?.holdWalletBackgroundTask(orderId) ?? false)
          } else {
            self?.walletBackgroundOrders.remove(orderId)
            if self?.walletBackgroundOrders.isEmpty == true {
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

    let chatNotificationsChannel = FlutterMethodChannel(
      name: "citizenapp/chat_notifications",
      binaryMessenger: binaryMessenger
    )
    chatNotificationsChannel.setMethodCallHandler { call, result in
      guard call.method == "clearConversationNotifications" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let arguments = call.arguments as? [String: Any],
        let conversationId = arguments["conversationId"] as? String,
        !conversationId.isEmpty
      else {
        result(
          FlutterError(
            code: "INVALID_CONVERSATION_ID",
            message: "聊天通知缺少会话标识",
            details: nil
          )
        )
        return
      }
      Self.clearDeliveredChatNotifications(
        conversationId: conversationId,
        result: result
      )
    }
    self.chatNotificationsChannel = chatNotificationsChannel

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

  /// APNs 使用既有 conversation_id 作为 threadIdentifier；查看会话后只删除该线程， / APNs uses the existing conversation_id as a threadIdentifier; only delete the thread after viewing the session,
  /// 不调用 removeAllDeliveredNotifications，避免误清其它聊天和广场通知。 / Do not call removeAllDeliveredNotifications to avoid clearing other chat and square notifications by mistake.
  private static func clearDeliveredChatNotifications(
    conversationId: String,
    result: @escaping FlutterResult
  ) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { notifications in
      let identifiers = notifications.compactMap { notification -> String? in
        let content = notification.request.content
        let payloadConversation = content.userInfo["conversation_id"] as? String
        return content.threadIdentifier == conversationId ||
          payloadConversation == conversationId
          ? notification.request.identifier
          : nil
      }
      center.removeDeliveredNotifications(withIdentifiers: identifiers)
      DispatchQueue.main.async { result(nil) }
    }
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

  private func holdWalletBackgroundTask(_ orderId: String) -> Bool {
    if walletBackgroundTask == .invalid {
      walletBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CitizenTopup") { [weak self] in
        _ = Self.logTopupPhase("ios_hold_expired")
        self?.walletBackgroundOrders.removeAll()
        self?.endWalletBackgroundTask()
      }
    }
    guard walletBackgroundTask != .invalid else { return false }
    walletBackgroundOrders.insert(orderId)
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
