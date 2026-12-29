// 聊天媒体、文件保护及MLS存储接线。 / Chat media, file protection and MLS storage wiring.

// 实现iOS聊天媒体选择和有界探测，返回固定错误分类。 / Implement iOS chat media selection and bounded detection, and return fixed error classification.

import AVFoundation
import Flutter
import QuickLook
import UIKit
import UniformTypeIdentifiers


final class ChatMediaChannel: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate,
  QLPreviewControllerDataSource {
  private static let channel = "citizenapp/chat/media"
  private static let maximumPathLength = 4096
  private static let maximumThumbnailBytes = 256 * 1024
  private weak var viewController: UIViewController?
  private var pendingPicker: (id: UUID, result: FlutterResult, maxBytes: Int64)?
  private var pendingExport: (controller: UIDocumentPickerViewController, result: FlutterResult, temporary: URL?)?
  private var pickerCopying = false
  private var previewFile: NSURL?

  private let methodChannel: FlutterMethodChannel
  init(binaryMessenger: FlutterBinaryMessenger) {
    methodChannel = FlutterMethodChannel(name: Self.channel, binaryMessenger: binaryMessenger)
    super.init()
    Self.clearStagedFiles()
    methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }
  deinit {
    if let file = pendingExport?.temporary { try? FileManager.default.removeItem(at: file) }
    methodChannel.setMethodCallHandler(nil)
  }
  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickFile":
      DispatchQueue.main.async { self.pickFile(call, result) }
    case "exportVoice":
      DispatchQueue.main.async { self.exportVoice(call, result) }
    case "exportChatTiming":
      DispatchQueue.main.async { self.exportChatTiming(call, result) }
    case "openFile":
      DispatchQueue.main.async { self.openFile(call, result) }
    case "probeVideo":
      probeVideo(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func openFile(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let failure = FlutterError(code: "attachment_open_failed", message: "无法打开文件", details: nil)
    guard let presenter = topViewController(), presenter.viewIfLoaded?.window != nil,
          !(presenter is QLPreviewController),
          let args = call.arguments as? [String: Any], let path = args["path"] as? String,
          path.hasPrefix("/"), path.utf8.count <= Self.maximumPathLength, !path.utf8.contains(0),
          let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      result(failure)
      return
    }
    let root = support.resolvingSymlinksInPath().appendingPathComponent("chat_data")
    let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard source.path.hasPrefix(root.path + "/"),
          source.path.dropFirst(root.path.count).split(separator: "/").contains("attachments"),
          (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
          QLPreviewController.canPreview(source as NSURL) else {
      result(failure)
      return
    }
    previewFile = source as NSURL
    let preview = QLPreviewController()
    preview.dataSource = self
    presenter.present(preview, animated: true)
    result(nil)
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewFile == nil ? 0 : 1 }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    previewFile!
  }

  private func probeVideo(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
          let path = arguments["path"] as? String,
          path.utf8.count <= Self.maximumPathLength,
          !path.utf8.contains(0),
          path.hasPrefix("/") else {
      result(FlutterError(code: "invalid_video", message: "视频探测参数无效", details: nil))
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let value = try Self.probeVideo(path)
        DispatchQueue.main.async { result(value) }
      } catch {
        // 不回传真实路径、AVFoundation详情或其它可识别设备数据。 / Do not return the real path, AVFoundation details or other identifiable device data.
        DispatchQueue.main.async {
          result(FlutterError(
            code: "video_probe_failed", message: "无法读取视频媒体", details: nil))
        }
      }
    }
  }

  private func pickFile(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let maxBytes = args["max_bytes"] as? Int64, maxBytes > 0 else {
      result(FlutterError(code: "picker_invalid", message: "文件选择上限无效", details: nil))
      return
    }
    guard pendingPicker == nil, pendingExport == nil else {
      result(FlutterError(code: "picker_busy", message: "已有文件选择正在进行", details: nil))
      return
    }
    guard let presenter = topViewController(), presenter.viewIfLoaded?.window != nil else {
      result(FlutterError(code: "picker_unavailable", message: "文件选择页面不可用", details: nil))
      return
    }
    let id = UUID()
    pendingPicker = (id, result, maxBytes)
    pickerCopying = false
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: [.data], asCopy: true)
    picker.delegate = self
    picker.allowsMultipleSelection = false
    presenter.present(picker, animated: true)
    picker.presentationController?.delegate = self
  }

  private func exportVoice(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard let presenter = exportPresenter(result) else { return }
    let manager = FileManager.default
    guard let args = call.arguments as? [String: Any], let path = args["path"] as? String,
          path.hasPrefix("/"), path.utf8.count <= Self.maximumPathLength, !path.utf8.contains(0),
          let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      result(FlutterError(code: "export_invalid", message: "原语音路径无效", details: nil))
      return
    }
    let root = support.resolvingSymlinksInPath().appendingPathComponent("chat_data")
    let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard source.path.hasPrefix(root.path + "/"),
          (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
      result(FlutterError(code: "export_invalid", message: "原语音文件不可读", details: nil))
      return
    }
    exportDocument(source, presenter: presenter, result: result)
  }

  private func exportChatTiming(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard let bytes = (call.arguments as? FlutterStandardTypedData)?.data,
          !bytes.isEmpty, bytes.count <= 512 * 1024 else {
      result(FlutterError(code: "export_invalid", message: "诊断报告无效", details: nil))
      return
    }
    guard let presenter = exportPresenter(result) else { return }
    // 系统保存面板只获得本次报告的临时副本。
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("citizenapp-chat-diagnostics.txt")
    do {
      try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      result(FlutterError(code: "export_copy_failed", message: "无法准备诊断报告", details: nil))
      return
    }
    exportDocument(file, presenter: presenter, temporary: file, result: result)
  }

  private func exportPresenter(_ result: FlutterResult) -> UIViewController? {
    guard pendingPicker == nil, pendingExport == nil,
          let presenter = topViewController(), presenter.viewIfLoaded?.window != nil else {
      result(FlutterError(code: "export_unavailable", message: "文件保存页面不可用", details: nil))
      return nil
    }
    return presenter
  }

  private func exportDocument(
    _ source: URL, presenter: UIViewController, temporary: URL? = nil, result: @escaping FlutterResult
  ) {
    let picker = UIDocumentPickerViewController(forExporting: [source], asCopy: true)
    pendingExport = (picker, result, temporary)
    picker.delegate = self
    presenter.present(picker, animated: true)
    picker.presentationController?.delegate = self
  }

  private func finishExport(_ controller: UIViewController, saved: Bool) -> Bool {
    guard let request = pendingExport, request.controller === controller else { return false }
    pendingExport = nil
    if let file = request.temporary { try? FileManager.default.removeItem(at: file) }
    request.result(saved)
    return true
  }

  public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if finishExport(controller, saved: false) { return }
    finishPicker(value: nil)
  }

  public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if finishExport(presentationController.presentedViewController, saved: false) { return }
    if !pickerCopying { finishPicker(value: nil) }
  }

  public func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    if finishExport(controller, saved: urls.count == 1) { return }
    guard urls.count == 1, let request = pendingPicker else {
      finishPicker(errorCode: "picker_invalid", message: "系统没有返回唯一可读取文件")
      return
    }
    let source = urls[0]
    pickerCopying = true
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let value = try Self.stageSelectedFile(source, maxBytes: request.maxBytes)
        DispatchQueue.main.async {
          guard self.pendingPicker?.id == request.id else {
            Self.deleteStaged(value)
            return
          }
          self.finishPicker(value: value)
        }
      } catch {
        DispatchQueue.main.async {
          guard self.pendingPicker?.id == request.id else { return }
          self.finishPicker(errorCode: "picker_copy_failed", message: "无法读取所选文件")
        }
      }
    }
  }

  private func finishPicker(
    value: [String: Any]? = nil, errorCode: String? = nil, message: String? = nil
  ) {
    guard let request = pendingPicker else {
      if let value { Self.deleteStaged(value) }
      return
    }
    pendingPicker = nil
    pickerCopying = false
    if let errorCode {
      request.result(FlutterError(code: errorCode, message: message, details: nil))
    } else {
      request.result(value)
    }
  }

  private func topViewController() -> UIViewController? {
    var current = viewController ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }.first(where: { $0.isKeyWindow })?.rootViewController
    while let presented = current?.presentedViewController { current = presented }
    return current
  }

  private static func stageSelectedFile(_ source: URL, maxBytes: Int64) throws -> [String: Any] {
    let accessed = source.startAccessingSecurityScopedResource()
    defer { if accessed { source.stopAccessingSecurityScopedResource() } }
    let values = try source.resourceValues(forKeys: [
      .isRegularFileKey, .fileSizeKey, .contentTypeKey,
    ])
    guard values.isRegularFile == true,
          Int64(values.fileSize ?? -1) >= 0,
          Int64(values.fileSize ?? -1) <= maxBytes else {
      throw ProbeError.unreadable
    }
    let fileName = safeFileName(source.lastPathComponent)
    let fileExtension = safeExtension(fileName)
    let mime = values.contentType?.preferredMIMEType
      .flatMap(validMime) ?? "application/octet-stream"
    let directory = stagingDirectory()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.complete])
    let destination = directory.appendingPathComponent(
      UUID().uuidString.lowercased() + fileExtension, isDirectory: false)
    guard destination.deletingLastPathComponent().standardizedFileURL ==
            directory.standardizedFileURL else {
      throw ProbeError.unreadable
    }

    guard let input = InputStream(url: source),
          let output = OutputStream(url: destination, append: false) else {
      throw ProbeError.unreadable
    }
    input.open()
    output.open()
    defer {
      input.close()
      output.close()
    }
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    var total: Int64 = 0
    do {
      while true {
        let read = input.read(&buffer, maxLength: buffer.count)
        if read < 0 { throw input.streamError ?? ProbeError.unreadable }
        if read == 0 { break }
        total += Int64(read)
        if total > maxBytes { throw ProbeError.unreadable }
        var written = 0
        while written < read {
          let count = buffer.withUnsafeBytes { raw in
            output.write(
              raw.baseAddress!.advanced(by: written).assumingMemoryBound(to: UInt8.self),
              maxLength: read - written)
          }
          if count <= 0 { throw output.streamError ?? ProbeError.unreadable }
          written += count
        }
      }
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
    return [
      "path": destination.path,
      "file_name": fileName,
      "mime": mime,
    ]
  }

  private static func safeFileName(_ source: String) -> String {
    let clean = source.trimmingCharacters(in: .whitespacesAndNewlines)
      .unicodeScalars.filter { $0.value >= 32 && $0.value != 127 && $0 != "/" && $0 != "\\" }
      .map(String.init).joined()
    if !clean.isEmpty && clean.utf8.count <= 255 { return clean }
    return "attachment" + safeExtension(clean)
  }

  private static func safeExtension(_ fileName: String) -> String {
    let value = URL(fileURLWithPath: fileName).pathExtension.lowercased()
    guard value.range(of: "^[a-z0-9]{1,16}$", options: .regularExpression) != nil else {
      return ""
    }
    return "." + value
  }

  private static func validMime(_ value: String) -> String? {
    let normalized = value.lowercased()
    return normalized.range(
      of: "^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$",
      options: .regularExpression) == nil ? nil : normalized
  }

  private static func stagingDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "chat_picker", isDirectory: true)
  }

  private static func deleteStaged(_ value: [String: Any]) {
    guard let path = value["path"] as? String else { return }
    try? FileManager.default.removeItem(atPath: path)
  }

  private static func clearStagedFiles() {
    let directory = stagingDirectory()
    guard directory.resolvingSymlinksInPath().path == directory.path else { return }
    guard let children = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]) else { return }
    for child in children where
      (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    {
      try? FileManager.default.removeItem(at: child)
    }
  }

  private static func probeVideo(_ path: String) throws -> [String: Any] {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
          !isDirectory.boolValue,
          FileManager.default.isReadableFile(atPath: path) else {
      throw ProbeError.unreadable
    }

    let asset = AVURLAsset(url: URL(fileURLWithPath: path, isDirectory: false))
    guard let track = asset.tracks(withMediaType: .video).first else {
      throw ProbeError.missingTrack
    }
    let transformed = track.naturalSize.applying(track.preferredTransform)
    let width = Int(abs(transformed.width).rounded())
    let height = Int(abs(transformed.height).rounded())
    let seconds = CMTimeGetSeconds(asset.duration)
    guard width > 0, height > 0, seconds.isFinite, seconds > 0 else {
      throw ProbeError.invalidMetadata
    }

    var value: [String: Any] = [
      "width": width,
      "height": height,
      "duration_ms": min(Int64((seconds * 1000).rounded()), Int64(UInt32.max)),
    ]
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 64, height: 64)
    generator.apertureMode = .encodedPixels
    let image = try generator.copyCGImage(at: .zero, actualTime: nil)
    if let bytes = UIImage(cgImage: image).jpegData(compressionQuality: 0.6),
       !bytes.isEmpty,
       bytes.count <= maximumThumbnailBytes {
      value["thumbnail_bytes"] = FlutterStandardTypedData(bytes: bytes)
    }
    return value
  }

  private enum ProbeError: Error {
    case unreadable
    case missingTrack
    case invalidMetadata
  }
}

// 校验iOS聊天文件保护并管理所属状态目录和MLS原生库接线。 / Check the iOS chat file to protect and manage the status directory and MLS native library wiring.

import Darwin
import Foundation
import MLS

final class ChatStorageChannel {
  private let securityChannel: FlutterMethodChannel
  init(binaryMessenger: FlutterBinaryMessenger) {
    // 空指针释放无状态，用真实符号引用保证 App 装载这一份 OpenMLS 动态库。 / The empty pointer releases stateless, and the real symbol reference is used to ensure that the App loads this OpenMLS dynamic library.
    mls_free_string(nil)
    securityChannel = FlutterMethodChannel(name: "citizenapp/chat/storage", binaryMessenger: binaryMessenger,
      codec: FlutterStandardMethodCodec.sharedInstance(), taskQueue: binaryMessenger.makeBackgroundTaskQueue?())
    securityChannel.setMethodCallHandler { call, result in
      if call.method == "eraseMlsStorage" {
        do { try Self.eraseMlsStorage(call); result(nil) }
        catch { result(FlutterError(code: "mls_storage_unavailable", message: "MLS安全存储清理失败", details: nil)) }
        return
      }
      if call.method == "prepareMlsStorage" {
        do { result(try Self.prepareMlsStorage(call)) }
        catch { result(FlutterError(code: "mls_storage_unavailable", message: "MLS安全存储不可用", details: nil)) }
        return
      }
      guard call.method == "prepareDataStorage" else { result(FlutterMethodNotImplemented); return }
      var stage = "support_directory"
      do {
        guard let args = call.arguments as? [String: Any],
              let value = args["scope"] as? String,
              let scope = DataScope(rawValue: value) else {
          throw CocoaError(.fileReadInvalidFileName)
        }
        result(try Self.prepareDataStorage(scope: scope, lease: args["lease"] as? String, stage: &stage))
      }
      catch {
        // 正式包仅记录固定阶段和系统错误码，不输出路径、userInfo或错误正文。 / The official package only records the fixed stage and system error code, and does not output the path, userInfo or error body.
        let failure = error as NSError
        let domains = [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain]
        let domain = domains.contains(failure.domain) ? failure.domain : "other"
        NSLog("公民聊天 storage stage=%@ domain=%@ code=%ld", stage, domain, failure.code)
        if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError {
          let causeDomain = domains.contains(cause.domain) ? cause.domain : "other"
          NSLog("公民聊天 storage underlying_domain=%@ code=%ld", causeDomain, cause.code)
        }
        result(FlutterError(code: "data_storage_unavailable", message: "聊天系统保护存储不可用",
          details: ["stage": stage, "domain": domain, "code": failure.code]))
      }
    }
  }
  deinit { securityChannel.setMethodCallHandler(nil) }
  /// 只删除聊天自有保护目录；整库清理仅由聊天既有全量擦除入口调用。 / Only delete the chat's own protection directory; the whole library cleaning can only be called by the chat's existing full erase entry.
  private static func eraseMlsStorage(_ call: FlutterMethodCall) throws {
    let manager = FileManager.default
    guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
          let args = call.arguments as? [String: Any] else { throw CocoaError(.fileReadInvalidFileName) }
    var target = support.resolvingSymlinksInPath().appendingPathComponent("chat_mls", isDirectory: true)
    if let user = args["user_id"] {
      guard let user = user as? String, !user.isEmpty, user.utf8.count <= 120, !user.contains(":") else { throw CocoaError(.fileReadInvalidFileName) }
      let name = user.utf8.map { String(format: "%02x", $0) }.joined()
      target.appendPathComponent(name, isDirectory: true)
    }
    guard target.resolvingSymlinksInPath().path == target.path else { throw CocoaError(.fileReadInvalidFileName) }
    if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
    if manager.fileExists(atPath: target.path) { throw CocoaError(.fileWriteUnknown) }
  }

  /// 聊天包在秘密生成前验证目录保护；已有目录缺状态时由读取接口明确失败。 / The chat package verifies the directory protection before it is secretly generated; when the directory is missing, the reading interface clearly fails.
  private static func prepareMlsStorage(_ call: FlutterMethodCall) throws -> [String: Any] {
    guard let args = call.arguments as? [String: Any], let user = args["user_id"] as? String,
          !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !user.contains(":"), user.utf8.count <= 4096,
          let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    let manager = FileManager.default
    // 系统容器路径可能含/var别名；先规范平台给出的根，再拒绝聊天子目录链接。 / The system container path may contain /var alias; first standardize the root given by the platform, and then reject the chat subdirectory link.
    let root = support.resolvingSymlinksInPath().appendingPathComponent("chat_mls", isDirectory: true)
    let name = user.utf8.map { String(format: "%02x", $0) }.joined()
    // UTF-8编码保持一一对应，不用字符替换造成不同用户目录碰撞。 / UTF-8 encoding is maintained one-to-one correspondence, and there is no need to replace characters to cause collisions between different user directories.
    guard name.count <= 240 else { throw CocoaError(.fileReadInvalidFileName) }
    let target = root.appendingPathComponent(name, isDirectory: true)
    for var directory in [root, target] {
      if manager.fileExists(atPath: directory.path) {
        let resource = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard resource.isSymbolicLink != true, resource.isDirectory == true,
              directory.resolvingSymlinksInPath().path == directory.path else { throw CocoaError(.fileReadInvalidFileName) }
      } else {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
          attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o700])
      }
      try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o700], ofItemAtPath: directory.path)
      var values = URLResourceValues(); values.isExcludedFromBackup = true
      try directory.setResourceValues(values)
      let attrs = try manager.attributesOfItem(atPath: directory.path)
      guard attrs[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication,
            (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700,
            try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else { throw CocoaError(.fileWriteUnknown) }
    }
    guard let items = manager.enumerator(at: target, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
      throw CocoaError(.fileReadUnknown)
    }
    do {
      for case var item as URL in items {
        guard try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: item.path)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try item.setResourceValues(values)
        let attrs = try manager.attributesOfItem(atPath: item.path)
        guard attrs[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication,
              try item.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else { throw CocoaError(.fileWriteUnknown) }
      }
    }
    // 平台只交付保护目录，身份首次准备由原生持久状态决定。 / The platform only delivers the protected directory, and the identity is determined by the native persistent state for the first time.
    return ["path": target.path]
  }

  /// 聊天唯一数据目录；首次解锁后可后台使用，不引入应用包装密钥。 / Chat unique data directory; after unlocking for the first time, it can be used in the background without introducing the application packaging key.
  private enum DataScope: String { case tree, root, database }

  private static func prepareDataStorage(scope: DataScope, lease: String?, stage: inout String) throws -> String {
    let manager = FileManager.default
    guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      throw CocoaError(.fileNoSuchFile)
    }
    let root = support.resolvingSymlinksInPath().appendingPathComponent("chat_data", isDirectory: true)
    guard root.resolvingSymlinksInPath().path == root.path else { throw CocoaError(.fileReadInvalidFileName) }
    stage = "data_directory_create"
    if !manager.fileExists(atPath: root.path) {
      try manager.createDirectory(at: root, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o700])
    }
    guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw CocoaError(.fileReadInvalidFileName) }
    stage = "data_directory_protect"
    try protectOwnedData(root, recursive: scope == .tree, expectedDirectory: true)
    if scope == .database {
      // Isar 3.3.2 使用数据文件及同目录锁文件。其它聊天文件不在数据库事务范围内。
      for name in ["chat.isar", "chat.isar.lock"] {
        try protectDataChild(root.appendingPathComponent(name)) {
          try protectOwnedData($0, recursive: false, expectedDirectory: false)
        }
      }
    }
    if let lease {
      guard scope == .root,
            lease.range(of: #"^\.chat_user_[0-9a-f]{64}\.mutation_lease$"#, options: .regularExpression) != nil else {
        throw CocoaError(.fileReadInvalidFileName)
      }
      try protectOwnedData(root.appendingPathComponent(lease), recursive: false, expectedDirectory: false)
    }
    return root.path
  }



  static func protectOwnedData(
    _ url: URL, recursive: Bool = true, expectedDirectory: Bool? = nil
  ) throws {
    let manager = FileManager.default
    let resource = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
    // 系统枚举可能返回/private/var别名；用真实类型拒绝链接，不比较路径拼写。 / The system enumeration may return /private/var alias; reject the link with the real type and do not compare the path spelling.
    guard resource.isSymbolicLink != true,
          resource.isDirectory == true || resource.isRegularFile == true,
          expectedDirectory == nil || resource.isDirectory == expectedDirectory else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    let permissions = resource.isDirectory == true ? 0o700 : 0o600
    try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        .posixPermissions: permissions], ofItemAtPath: url.path)
    var protected = url
    var values = URLResourceValues(); values.isExcludedFromBackup = true
    try protected.setResourceValues(values)
    let attributes = try manager.attributesOfItem(atPath: url.path)
    guard attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication,
          (attributes[.posixPermissions] as? NSNumber)?.intValue == permissions,
          try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
      throw CocoaError(.fileWriteUnknown)
    }
    if recursive && resource.isDirectory == true {
      for child in try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
        try protectDataChild(child) { try protectOwnedData($0) }
      }
    }
  }

  /// 枚举后消失的非数据库子项无需再保护；仍存在的文件（含链接）必须完成原校验。
  static func protectDataChild(_ child: URL, protect: (URL) throws -> Void) throws {
    do {
      try protect(child)
    } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
      guard child.lastPathComponent != "chat.isar" else { throw error }
      let disappeared = child.withUnsafeFileSystemRepresentation { path in
        guard let path else { return false }
        var info = stat()
        return lstat(path, &info) == -1 && errno == ENOENT
      }
      if !disappeared { throw error }
    }
  }
}
