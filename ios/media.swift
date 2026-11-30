// 广场媒体、播放及视频硬件转码。 / Square media, playback and video hardware transcoding.

// 提供iOS广场受保护媒体文件、范围读取、播放和视频处理通道。 / Provide iOS square protected media files, range reading, playback and video processing channels.

import Flutter
import Foundation
import Darwin
import AVFoundation
import AVKit
import UniformTypeIdentifiers

// 历史媒体的本机安全读取顶，统一1024进制；会员成品额度仍由服务端交付。 / The local secure reading top of historical media is unified in 1024 decimal system; the quota of finished members is still delivered by the server.
private let maxMediaBytes: Int64 = 3 * 1024 * 1024 * 1024

/// 公民广场媒体原生通道；跨端字段统一使用 snake_case。 / Native channel of citizen square media; cross-end fields use snake_case uniformly.
final class SquareMediaChannel {
  static let channelName = "citizenapp/square_media"

  private let channel: FlutterMethodChannel
  private let transcoder = SquareVideoTranscoder()
  private let playback = SquarePlayback()
  private var playbackInitializationFailed = false

  init(binaryMessenger: FlutterBinaryMessenger, registrar: FlutterApplicationRegistrar? = nil) {
    channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: binaryMessenger
    )
    registrar?.register(SquarePlayerFactory(channel: channel, playback: playback), withId: "citizenapp/square_video")
    do {
      _ = try Self.playbackDirectory()
    } catch {
      playbackInitializationFailed = true
    }
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  deinit {
    Array(playback.players.values).forEach { $0.dispose() }
    transcoder.cancel()
    channel.setMethodCallHandler(nil)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pause_playback", "dispose_playback":
      if let args = call.arguments as? [String: Any], let id = args["player_id"] as? Int {
        if call.method == "pause_playback" { playback.players[id]?.pause() }
        else { playback.players[id]?.dispose() }
      }
      result(nil)
    case "capabilities":
      result(transcoder.capabilities())
    case "transcode_video":
      do {
        let request = try SquareVideoRequest(arguments: call.arguments)
        transcoder.transcode(request) { transcodeResult in
          DispatchQueue.main.async {
            switch transcodeResult {
            case let .success(value):
              result(value)
            case let .failure(error):
              result(
                FlutterError(
                  code: "square_media_transcode_failed",
                  message: error.localizedDescription,
                  details: nil
                )
              )
            }
          }
        }
      } catch {
        result(
          FlutterError(
            code: "square_media_invalid",
            message: error.localizedDescription,
            details: nil
          )
        )
      }
    case "prepare_playback_file", "verify_playback_file", "delete_playback_file":
      do {
        guard !playbackInitializationFailed else {
          throw SquareMediaError.processing("本地播放残留清理失败")
        }
        guard let values = call.arguments as? [String: Any] else {
          throw SquareMediaError.invalidRequest("本地播放参数无效")
        }
        if call.method == "prepare_playback_file" {
          let size = try values.requiredInt64("byte_size")
          guard size > 0, size <= maxMediaBytes else {
            throw SquareMediaError.invalidRequest("本地视频大小无效")
          }
          let root = try Self.playbackDirectory()
          let disk = try FileManager.default.attributesOfFileSystem(forPath: root.path)
          guard let free = disk[.systemFreeSize] as? NSNumber,
                free.int64Value >= size + 1_048_576 else {
            throw SquareMediaError.processing("本地播放空间不足")
          }
          let file = root.appendingPathComponent(UUID().uuidString + ".mp4")
          let fd = Darwin.open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
          guard fd >= 0 else { throw SquareMediaError.processing("本地播放文件创建失败") }
          Darwin.close(fd)
          do {
            try Self.protect(file)
            try Self.checkFile(file, size: 0)
            Self.playbackFiles.insert(file.path)
          } catch {
            try FileManager.default.removeItem(at: file)
            guard try !Self.existsWithoutFollowing(file.path) else {
              throw SquareMediaError.processing("本地播放文件清理失败")
            }
            throw error
          }
          result(file.path)
        } else {
          let path = try values.requiredString("output_path")
          let file = try Self.ownedFile(path)
          if call.method == "verify_playback_file" {
            let size = try values.requiredInt64("byte_size")
            guard size > 0, size <= maxMediaBytes else {
              throw SquareMediaError.invalidRequest("本地视频大小无效")
            }
            try Self.checkFile(file, size: size)
          } else {
            if try Self.existsWithoutFollowing(path) {
              try Self.checkFile(file, size: nil)
              try FileManager.default.removeItem(at: file)
            }
            guard try !Self.existsWithoutFollowing(path) else {
              throw SquareMediaError.processing("本地播放文件清理失败")
            }
            Self.playbackFiles.remove(path)
          }
          result(nil)
        }
      } catch {
        result(FlutterError(code: "square_media_playback_failed",
                            message: "本地播放文件保护、空间或清理检查失败", details: nil))
      }
    case "cancel_video":
      transcoder.cancel()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
  // 仅管理本通道专属目录；进程首次使用清理崩溃残留，不触及其他缓存或钱包。 / Only manage the exclusive directory of this channel; the process uses it for the first time to clean up the crash residue and does not touch other caches or wallets.
  private static var playbackRoot: URL?
  private static var playbackFiles = Set<String>()

  private static func existsWithoutFollowing(_ path: String) throws -> Bool {
    var info = stat()
    if lstat(path, &info) == 0 { return true }
    guard errno == ENOENT else {
      throw SquareMediaError.processing("本地播放文件回读失败")
    }
    return false
  }

  private static func protect(_ url: URL) throws {
    try FileManager.default.setAttributes([
      .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
      .posixPermissions: url.hasDirectoryPath ? 0o700 : 0o600
    ], ofItemAtPath: url.path)
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try target.setResourceValues(values)
  }

  private static func checkOwnedRegularFile(_ file: URL) throws -> [FileAttributeKey: Any] {
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    guard attrs[.type] as? FileAttributeType == .typeRegular,
          (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600,
          (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
          file.resolvingSymlinksInPath().path == file.path
    else { throw SquareMediaError.processing("本地播放文件归属失败") }
    return attrs
  }

  private static func checkFile(_ file: URL, size: Int64?) throws {
    let attrs = try checkOwnedRegularFile(file)
    guard
          attrs[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication,
          try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    else { throw SquareMediaError.processing("本地播放文件保护失败") }
    if let size, (attrs[.size] as? NSNumber)?.int64Value != size {
      throw SquareMediaError.processing("本地播放文件长度不一致")
    }
  }

  private static func playbackDirectory() throws -> URL {
    if let root = playbackRoot { return root }
    let fm = FileManager.default
    let cache = try fm.url(for: .cachesDirectory, in: .userDomainMask,
                           appropriateFor: nil, create: true).resolvingSymlinksInPath()
    let root = cache.appendingPathComponent("square_video_playback", isDirectory: true)
    if !fm.fileExists(atPath: root.path) {
      try fm.createDirectory(at: root, withIntermediateDirectories: false,
                             attributes: [.posixPermissions: 0o700,
                                          .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }
    let attrs = try fm.attributesOfItem(atPath: root.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory,
          root.resolvingSymlinksInPath().path == root.path,
          (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    else { throw SquareMediaError.processing("本地播放目录无效") }
    try protect(root)
    let protected = try fm.attributesOfItem(atPath: root.path)
    guard (protected[.posixPermissions] as? NSNumber)?.intValue == 0o700,
          protected[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication,
          try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    else { throw SquareMediaError.processing("本地播放目录保护失败") }
    for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
      guard file.pathExtension == "mp4",
            UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else {
        throw SquareMediaError.processing("本地播放目录存在未知文件")
      }
      // 崩溃可能发生在空文件的保护登记完成前；校验专属归属后仍必须清掉。 / The crash may occur before the protection registration of the empty file is completed; it must still be cleared after checking the exclusive ownership.
      _ = try checkOwnedRegularFile(file)
      try fm.removeItem(at: file)
      guard try !existsWithoutFollowing(file.path) else {
        throw SquareMediaError.processing("本地播放残留清理失败")
      }
    }
    playbackRoot = root
    return root
  }

  private static func ownedFile(_ path: String) throws -> URL {
    let root = try playbackDirectory()
    let file = URL(fileURLWithPath: path)
    guard file.deletingLastPathComponent().path == root.path,
          file.path == path, file.pathExtension == "mp4",
          UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
          playbackFiles.contains(path) else {
      throw SquareMediaError.invalidRequest("本地播放文件归属无效")
    }
    return file
  }
}

struct SquareVideoRequest {
  let inputPath: String
  let outputPath: String
  let coverPath: String
  let videoWidth: Int
  let videoHeight: Int
  let videoBitrate: Int
  let videoPeakBitrate: Int
  let audioBitrate: Int
  let audioSampleRate: Int
  let videoFrameRate: Int
  let keyframeSecs: Int
  let videoMaxSeconds: Int
  let videoMaxBytes: Int64
  let coverDimension: Int
  let coverQuality: Int
  let coverBytes: Int

  init(arguments: Any?) throws {
    guard let values = arguments as? [String: Any] else {
      throw SquareMediaError.invalidRequest("视频参数不是对象")
    }
    inputPath = try values.requiredString("input_path")
    outputPath = try values.requiredString("output_path")
    coverPath = try values.requiredString("cover_path")
    videoWidth = try values.requiredInt("video_width")
    videoHeight = try values.requiredInt("video_height")
    videoBitrate = try values.requiredInt("video_bitrate")
    videoPeakBitrate = try values.requiredInt("video_peak_bitrate")
    audioBitrate = try values.requiredInt("audio_bitrate")
    audioSampleRate = try values.requiredInt("audio_sample_rate")
    videoFrameRate = try values.requiredInt("video_frame_rate")
    keyframeSecs = try values.requiredInt("keyframe_secs")
    videoMaxSeconds = try values.requiredInt("video_max_seconds")
    videoMaxBytes = try values.requiredInt64("video_max_bytes")
    coverDimension = try values.requiredInt("cover_dimension")
    coverQuality = try values.requiredInt("cover_quality")
    coverBytes = try values.requiredInt("cover_bytes")

    guard videoWidth >= 2, videoWidth <= 1920,
          videoHeight >= 2, videoHeight <= 1080,
          videoBitrate > 0, audioBitrate > 0, videoPeakBitrate > 0,
          audioSampleRate == 48_000,
          videoFrameRate > 0, videoFrameRate <= 30,
          keyframeSecs == 2,
          videoMaxSeconds > 0, videoMaxSeconds <= 10_800,
          videoMaxBytes > 0, videoMaxBytes <= maxMediaBytes,
          coverDimension > 0, coverDimension <= 720,
          coverQuality > 0, coverQuality <= 100,
          coverBytes > 0, coverBytes <= 512 * 1024
    else {
      throw SquareMediaError.invalidRequest("视频参数超出允许范围")
    }
  }
}

enum SquareMediaError: LocalizedError {
  case invalidRequest(String)
  case unsupported(String)
  case processing(String)
  case cancelled

  var errorDescription: String? {
    switch self {
    case let .invalidRequest(message), let .unsupported(message), let .processing(message):
      return message
    case .cancelled:
      return "视频处理已取消"
    }
  }
}

private extension Dictionary where Key == String, Value == Any {
  func requiredString(_ key: String) throws -> String {
    guard let value = self[key] as? String, !value.isEmpty else {
      throw SquareMediaError.invalidRequest("\(key) 缺失")
    }
    return value
  }

  func requiredInt(_ key: String) throws -> Int {
    guard let number = self[key] as? NSNumber else {
      throw SquareMediaError.invalidRequest("\(key) 缺失")
    }
    return number.intValue
  }

  func requiredInt64(_ key: String) throws -> Int64 {
    guard let number = self[key] as? NSNumber else {
      throw SquareMediaError.invalidRequest("\(key) 缺失")
    }
    return number.int64Value
  }
}

/// AVPlayer只通过本资源加载器读取App交付的有界字节；不持有URL或凭据。 / AVPlayer only reads the bounded bytes delivered by the App through this resource loader; it does not hold URL or credentials.
final class SquareRangeLoader: NSObject, AVAssetResourceLoaderDelegate {
  typealias Read = (Int64, Int, @escaping (Result<Data, Error>) -> Void) -> Void
  let total: Int64
  let read: Read
  private var pending = Set<ObjectIdentifier>()
  private var closed = false
  init(total: Int64, read: @escaping Read) { self.total = total; self.read = read }
  static func count(offset: Int64, requested: Int64, total: Int64) -> Int {
    guard offset >= 0, requested > 0, total > offset else { return 0 }
    return Int(min(524288, requested, total-offset))
  }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
      shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
    guard !closed else { return false }
    let key = ObjectIdentifier(request)
    pending.insert(key)
    request.contentInformationRequest?.contentType = UTType.mpeg4Movie.identifier
    request.contentInformationRequest?.contentLength = total
    request.contentInformationRequest?.isByteRangeAccessSupported = true
    pump(request)
    return true
  }
  private func pump(_ request: AVAssetResourceLoadingRequest) {
    let key = ObjectIdentifier(request)
    guard !closed, pending.contains(key), !request.isCancelled else { return }
    guard let data = request.dataRequest else {
      pending.remove(key); request.finishLoading(); return
    }
    let offset = max(data.requestedOffset, data.currentOffset)
    let end = data.requestsAllDataToEndOfResource ? total : min(total, data.requestedOffset + Int64(data.requestedLength))
    let count = Self.count(offset: offset, requested: end-offset, total: total)
    if count == 0 { pending.remove(key); request.finishLoading(); return }
    read(offset,count) { [weak self, weak request] result in
      DispatchQueue.main.async {
        guard let self, let request, !self.closed, self.pending.contains(key), !request.isCancelled else { return }
        switch result {
        case let .success(bytes) where bytes.count == count:
          request.dataRequest?.respond(with: bytes)
          self.pump(request)
        default:
          self.pending.remove(key)
          request.finishLoading(with: NSError(domain: "citizenmedia",code: 1))
        }
      }
    }
  }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
    pending.remove(ObjectIdentifier(request))
  }
  func close() { closed = true; pending.removeAll() }
}

private final class SquarePlayback { var players = [Int:SquarePlayer]() }

private final class SquarePlayerFactory: NSObject, FlutterPlatformViewFactory {
  private let channel: FlutterMethodChannel
  private let playback: SquarePlayback
  init(channel: FlutterMethodChannel, playback: SquarePlayback) { self.channel = channel; self.playback = playback }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    let values = args as? [String: Any] ?? [:]
    let id=values["player_id"] as? Int ?? -1
    playback.players[id]?.dispose()
    return SquarePlayer(frame: frame, id:id,
      total: (values["byte_size"] as? NSNumber)?.int64Value ?? 0, channel: channel, playback:playback)
  }
}

/// 平台View使用标准子控制器归属，播放器控制与全屏呈现由所属Flutter控制器承接。 / The platform View uses the standard sub-controller, and the player control and full-screen presentation are undertaken by the affiliated Flutter controller.
private final class SquarePlayerView: UIView {
  weak var controller: AVPlayerViewController?
  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, let controller, controller.parent == nil else { return }
    var responder: UIResponder? = next
    while let current = responder {
      if let parent = current as? UIViewController {
        parent.addChild(controller)
        controller.didMove(toParent:parent)
        return
      }
      responder = current.next
    }
  }
}

private final class SquarePlayer: NSObject, FlutterPlatformView {
  private weak var playback: SquarePlayback?
  private let id: Int
  private let player = AVPlayer()
  private let controller = AVPlayerViewController()
  private let root: SquarePlayerView
  private var loader: SquareRangeLoader?
  private var observation: NSKeyValueObservation?
  private var disposed = false
  init(frame: CGRect, id: Int, total: Int64, channel: FlutterMethodChannel, playback:SquarePlayback) {
    self.id = id
    self.playback = playback
    self.root = SquarePlayerView(frame:frame)
    super.init()
    controller.view.frame = root.bounds
    controller.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
    root.addSubview(controller.view)
    root.controller = controller
    guard id >= 0, total > 0, total <= maxMediaBytes, playback.players[id] == nil else { return }
    playback.players[id] = self
    let loader = SquareRangeLoader(total: total) { [weak self] offset, length, done in
      guard let self, !self.disposed else { done(.failure(NSError(domain:"citizenmedia",code:2))); return }
      channel.invokeMethod("read_range", arguments: ["player_id":id,"offset":offset,"length":length]) { value in
        guard !self.disposed, let values = value as? [String:Any],
          (values["offset"] as? NSNumber)?.int64Value == offset,
          (values["total"] as? NSNumber)?.int64Value == total,
          values["content_type"] as? String == "video/mp4",
          let bytes = values["bytes"] as? FlutterStandardTypedData, bytes.data.count == length
        else { done(.failure(NSError(domain:"citizenmedia",code:3))); return }
        done(.success(bytes.data))
      }
    }
    self.loader = loader
    let asset = AVURLAsset(url: URL(string:"citizenmedia://player/\(id)")!)
    asset.resourceLoader.setDelegate(loader, queue: .main)
    let item = AVPlayerItem(asset:asset)
    observation = item.observe(\.status, options:[.new]) { [weak self] item, _ in
      if item.status == .failed, let self, !self.disposed {
        DispatchQueue.main.async { channel.invokeMethod("playback_failed",arguments:["player_id":id]) }
      }
    }
    player.replaceCurrentItem(with:item)
    controller.player = player
    controller.showsPlaybackControls = true
    player.play()
  }
  func view() -> UIView { root }
  func pause() { player.pause() }
  func dispose() {
    guard !disposed else { return }
    disposed = true
    player.pause()
    loader?.close()
    player.replaceCurrentItem(with:nil)
    controller.player = nil
    controller.willMove(toParent:nil)
    controller.view.removeFromSuperview()
    controller.removeFromParent()
    observation = nil
    loader = nil
    playback?.players.removeValue(forKey:id)
  }
  deinit { dispose() }
}

// 使用VideoToolbox硬件HEVC转码并校验实际硬件能力。 / Use VideoToolbox hardware HEVC to transcode and verify the actual hardware capability.

@preconcurrency import AVFoundation
import CoreMedia
import UIKit
import VideoToolbox

/// iOS 广场 HEVC 转码器；只调用 VideoToolbox 硬件路径，不引入软件编码器。 / iOS Square HEVC transcoder; only call the VideoToolbox hardware path, do not introduce the software encoder.
final class SquareVideoTranscoder {
  private let lock = NSLock()
  private var task: Task<Void, Never>?
  private var reader: AVAssetReader?
  private var writer: AVAssetWriter?

  func capabilities() -> [String: Bool] {
    [
      "can_encode_hevc": Self.supportsHardwareHevcEncoding(),
      "can_decode_hevc": VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
    ]
  }

  /// 通过实际创建“只允许硬件”的 VideoToolbox 会话探测能力，避免把软件回退误报为可用。 / By actually creating the VideoToolbox session detection ability that "only hardware is allowed", avoid the software back and falsely reported as available.
  private static func supportsHardwareHevcEncoding() -> Bool {
    var session: VTCompressionSession?
    let specification = [
      "RequireHardwareAcceleratedVideoEncoder": true,
    ] as CFDictionary
    let status = VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      width: 64,
      height: 64,
      codecType: kCMVideoCodecType_HEVC,
      encoderSpecification: specification,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil,
      outputCallback: nil,
      refcon: nil,
      compressionSessionOut: &session
    )
    if let session {
      VTCompressionSessionInvalidate(session)
    }
    return status == noErr && session != nil
  }

  func cancel() {
    lock.lock()
    let currentTask = task
    let currentReader = reader
    let currentWriter = writer
    task = nil
    reader = nil
    writer = nil
    lock.unlock()
    currentTask?.cancel()
    currentReader?.cancelReading()
    currentWriter?.cancelWriting()
  }

  func transcode(
    _ request: SquareVideoRequest,
    completion: @escaping (Result<[String: Any], Error>) -> Void
  ) {
    lock.lock()
    guard task == nil else {
      lock.unlock()
      completion(.failure(SquareMediaError.processing("已有视频正在处理")))
      return
    }
    let newTask = Task {
      do {
        let value = try await run(request)
        finishTask()
        completion(.success(value))
      } catch {
        try? FileManager.default.removeItem(atPath: request.outputPath)
        try? FileManager.default.removeItem(atPath: request.coverPath)
        finishTask()
        completion(.failure(error))
      }
    }
    task = newTask
    lock.unlock()
  }

  private func finishTask() {
    lock.lock()
    task = nil
    reader = nil
    writer = nil
    lock.unlock()
  }

  private func run(_ request: SquareVideoRequest) async throws -> [String: Any] {
    guard Self.supportsHardwareHevcEncoding(),
          VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    else {
      throw SquareMediaError.unsupported("当前设备不具备硬件 HEVC 编解码能力")
    }
    try Task.checkCancellation()
    let inputURL = URL(fileURLWithPath: request.inputPath)
    let outputURL = URL(fileURLWithPath: request.outputPath)
    let coverURL = URL(fileURLWithPath: request.coverPath)
    guard FileManager.default.fileExists(atPath: inputURL.path),
          inputURL.standardizedFileURL != outputURL.standardizedFileURL
    else {
      throw SquareMediaError.invalidRequest("输入视频不存在或输出路径覆盖原文件")
    }
    try? FileManager.default.removeItem(at: outputURL)
    try? FileManager.default.removeItem(at: coverURL)
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    let asset = AVURLAsset(url: inputURL)
    guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
      throw SquareMediaError.invalidRequest("文件不包含视频轨")
    }
    let duration = try await asset.load(.duration)
    let videoSecs = Int(ceil(duration.seconds))
    guard videoSecs > 0, videoSecs <= request.videoMaxSeconds else {
      throw SquareMediaError.invalidRequest("视频时长超出会员上限")
    }
    try await rejectHdrOrDolbyVision(videoTrack)

    let naturalSize = try await videoTrack.load(.naturalSize)
    let preferredTransform = try await videoTrack.load(.preferredTransform)
    let orientedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
    let sourceWidth = abs(orientedRect.width)
    let sourceHeight = abs(orientedRect.height)
    let targetSize = fitVideo(
      width: sourceWidth,
      height: sourceHeight,
      videoWidth: CGFloat(request.videoWidth),
      videoHeight: CGFloat(request.videoHeight)
    )
    let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
    let videoFrameRate = max(1, min(Float(request.videoFrameRate), nominalFrameRate > 0 ? nominalFrameRate : 30))

    let videoComposition = AVMutableVideoComposition()
    videoComposition.renderSize = targetSize
    videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(videoFrameRate.rounded()))
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
    let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
    var transform = preferredTransform
    transform = transform.concatenating(
      CGAffineTransform(translationX: -orientedRect.minX, y: -orientedRect.minY)
    )
    transform = transform.concatenating(
      CGAffineTransform(
        scaleX: targetSize.width / sourceWidth,
        y: targetSize.height / sourceHeight
      )
    )
    layerInstruction.setTransform(transform, at: .zero)
    instruction.layerInstructions = [layerInstruction]
    videoComposition.instructions = [instruction]

    let assetReader = try AVAssetReader(asset: asset)
    let videoOutput = AVAssetReaderVideoCompositionOutput(
      videoTracks: [videoTrack],
      videoSettings: [
        kCVPixelBufferPixelFormatTypeKey as String:
          kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
      ]
    )
    videoOutput.videoComposition = videoComposition
    videoOutput.alwaysCopiesSampleData = false
    guard assetReader.canAdd(videoOutput) else {
      throw SquareMediaError.processing("无法建立视频读取管线")
    }
    assetReader.add(videoOutput)

    let assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    assetWriter.shouldOptimizeForNetworkUse = true
    let videoInput = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc,
        AVVideoWidthKey: Int(targetSize.width),
        AVVideoHeightKey: Int(targetSize.height),
        AVVideoColorPropertiesKey: [
          AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
          AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
          AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: request.videoBitrate,
          AVVideoExpectedSourceFrameRateKey: Int(videoFrameRate.rounded()),
          AVVideoMaxKeyFrameIntervalDurationKey: request.keyframeSecs,
          AVVideoAllowFrameReorderingKey: false,
          AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel,
        ],
      ]
    )
    videoInput.expectsMediaDataInRealTime = false
    guard assetWriter.canAdd(videoInput) else {
      throw SquareMediaError.processing("设备拒绝目标 HEVC Main 参数")
    }
    assetWriter.add(videoInput)

    var audioOutput: AVAssetReaderTrackOutput?
    var audioInput: AVAssetWriterInput?
    if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
      let output = AVAssetReaderTrackOutput(
        track: audioTrack,
        outputSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM,
          AVSampleRateKey: request.audioSampleRate,
        ]
      )
      output.alwaysCopiesSampleData = false
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVEncoderBitRateKey: request.audioBitrate,
          AVSampleRateKey: request.audioSampleRate,
          AVNumberOfChannelsKey: 2,
        ]
      )
      guard assetReader.canAdd(output), assetWriter.canAdd(input) else {
        throw SquareMediaError.processing("无法建立 AAC-LC 音频管线")
      }
      assetReader.add(output)
      assetWriter.add(input)
      audioOutput = output
      audioInput = input
    }

    setActivePipeline(reader: assetReader, writer: assetWriter)
    guard assetWriter.startWriting(), assetReader.startReading() else {
      throw assetWriter.error ?? assetReader.error ?? SquareMediaError.processing("媒体管线启动失败")
    }
    assetWriter.startSession(atSourceTime: .zero)
    try await copySamples(
      reader: assetReader,
      writer: assetWriter,
      videoOutput: videoOutput,
      videoInput: videoInput,
      audioOutput: audioOutput,
      audioInput: audioInput
    )
    try Task.checkCancellation()
    try await createCover(
      asset: AVURLAsset(url: outputURL),
      destination: coverURL,
      maxEdge: request.coverDimension
    )
    return try await inspectOutput(
      outputURL,
      coverURL: coverURL,
      request: request
    )
  }

  /// 隔离同步锁，避免在异步函数体内直接调用锁 API。 / Isolate the synchronous lock and avoid calling the lock API directly in the asynchronous function body.
  private func setActivePipeline(reader: AVAssetReader, writer: AVAssetWriter) {
    lock.lock()
    self.reader = reader
    self.writer = writer
    lock.unlock()
  }

  private func copySamples(
    reader: AVAssetReader,
    writer: AVAssetWriter,
    videoOutput: AVAssetReaderOutput,
    videoInput: AVAssetWriterInput,
    audioOutput: AVAssetReaderOutput?,
    audioInput: AVAssetWriterInput?
  ) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, Error>) in
      let group = DispatchGroup()
      let finishLock = NSLock()
      var firstError: Error?

      func pump(
        output: AVAssetReaderOutput,
        input: AVAssetWriterInput,
        queue: DispatchQueue
      ) {
        group.enter()
        var finished = false
        input.requestMediaDataWhenReady(on: queue) {
          guard !finished else { return }
          while input.isReadyForMoreMediaData {
            guard let sample = output.copyNextSampleBuffer() else {
              finished = true
              input.markAsFinished()
              group.leave()
              return
            }
            if !input.append(sample) {
              finished = true
              input.markAsFinished()
              finishLock.lock()
              firstError = firstError ?? writer.error ?? SquareMediaError.processing("写入媒体样本失败")
              finishLock.unlock()
              group.leave()
              return
            }
          }
        }
      }

      pump(
        output: videoOutput,
        input: videoInput,
        queue: DispatchQueue(label: "citizenapp.square_media.video")
      )
      if let audioOutput, let audioInput {
        pump(
          output: audioOutput,
          input: audioInput,
          queue: DispatchQueue(label: "citizenapp.square_media.audio")
        )
      }
      group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
        if let firstError {
          reader.cancelReading()
          writer.cancelWriting()
          continuation.resume(throwing: firstError)
          return
        }
        guard reader.status == .completed else {
          writer.cancelWriting()
          continuation.resume(
            throwing: reader.error ?? SquareMediaError.processing("读取媒体失败")
          )
          return
        }
        writer.finishWriting {
          if writer.status == .completed {
            continuation.resume()
          } else {
            continuation.resume(
              throwing: writer.error ?? SquareMediaError.processing("封装 MP4 失败")
            )
          }
        }
      }
    }
  }

  private func rejectHdrOrDolbyVision(_ track: AVAssetTrack) async throws {
    let descriptions = try await track.load(.formatDescriptions)
    for description in descriptions {
      let subtype = CMFormatDescriptionGetMediaSubType(description).fourCC
      if subtype == "dvh1" || subtype == "dvhe" {
        throw SquareMediaError.unsupported("禁止 Dolby Vision 视频")
      }
      guard let rawExtensions = CMFormatDescriptionGetExtensions(description) else {
        continue
      }
      let extensions = rawExtensions as NSDictionary
      let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String
      if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) ||
          transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
      {
        throw SquareMediaError.unsupported("HDR 视频不允许发布，请先转为 SDR")
      }
    }
  }

  private func fitVideo(
    width: CGFloat,
    height: CGFloat,
    videoWidth: CGFloat,
    videoHeight: CGFloat
  ) -> CGSize {
    let boundWidth = height > width ? videoHeight : videoWidth
    let boundHeight = height > width ? videoWidth : videoHeight
    let scale = min(1, min(boundWidth / width, boundHeight / height))
    let outputWidth = max(2, floor(width * scale / 2) * 2)
    let outputHeight = max(2, floor(height * scale / 2) * 2)
    return CGSize(width: outputWidth, height: outputHeight)
  }

  private func createCover(asset: AVAsset, destination: URL, maxEdge: Int) async throws {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
    let duration = try await asset.load(.duration)
    let coverTime = min(1, max(0, duration.seconds / 2))
    let image = try generator.copyCGImage(
      at: CMTime(seconds: coverTime, preferredTimescale: 600),
      actualTime: nil
    )
    guard let data = UIImage(cgImage: image).pngData(), !data.isEmpty else {
      throw SquareMediaError.processing("视频封面 PNG 编码失败")
    }
    try data.write(to: destination, options: .atomic)
  }

  private func inspectOutput(
    _ url: URL,
    coverURL: URL,
    request: SquareVideoRequest
  ) async throws -> [String: Any] {
    let byteSize = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
    let coverByteSize = try FileManager.default.attributesOfItem(atPath: coverURL.path)[.size] as? NSNumber
    guard let byteSize, byteSize.int64Value > 0, byteSize.int64Value <= request.videoMaxBytes,
          let coverByteSize, coverByteSize.int64Value > 0
    else {
      throw SquareMediaError.processing("视频或封面文件大小不合法")
    }
    guard try isFastStart(url) else {
      throw SquareMediaError.processing("MP4 未满足 faststart")
    }
    let asset = AVURLAsset(url: url)
    guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
      throw SquareMediaError.processing("成品缺少视频轨")
    }
    let descriptions = try await videoTrack.load(.formatDescriptions)
    guard descriptions.count == 1,
          CMFormatDescriptionGetMediaSubType(descriptions[0]).fourCC == "hvc1"
    else {
      throw SquareMediaError.processing("视频 sample entry 不是 hvc1")
    }
    try await rejectHdrOrDolbyVision(videoTrack)
    if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
      let audioDescriptions = try await audioTrack.load(.formatDescriptions)
      guard let description = audioDescriptions.first,
            CMFormatDescriptionGetMediaSubType(description) == kAudioFormatMPEG4AAC,
            let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description),
            Int(stream.pointee.mSampleRate.rounded()) == request.audioSampleRate
      else {
        throw SquareMediaError.processing("音频不是 AAC-LC 48kHz")
      }
    }
    let duration = try await asset.load(.duration)
    let videoSecs = Int(ceil(duration.seconds))
    let naturalSize = try await videoTrack.load(.naturalSize)
    let preferredTransform = try await videoTrack.load(.preferredTransform)
    let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
    let videoFrameRate = try await videoTrack.load(.nominalFrameRate)
    let average = Int(Double(byteSize.int64Value * 8) / duration.seconds)
    let peak = try await peakBitrate(asset)
    return [
      "video_secs": videoSecs,
      "pixel_width": Int(abs(rect.width)),
      "pixel_height": Int(abs(rect.height)),
      "video_frame_rate": Double(videoFrameRate),
      "video_average_bitrate": average,
      "video_peak_bitrate": peak,
      "byte_size": byteSize.int64Value,
      "cover_byte_size": coverByteSize.int64Value,
      "video_codec": "hevc",
      "sample_entry": "hvc1",
      "fast_start": true,
      "is_sdr": true,
    ]
  }

  private func peakBitrate(_ asset: AVAsset) async throws -> Int {
    var buckets: [Int64: Int64] = [:]
    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    for track in videoTracks + audioTracks {
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
      guard reader.canAdd(output) else { continue }
      reader.add(output)
      guard reader.startReading() else { throw reader.error ?? SquareMediaError.processing("码率复核失败") }
      while let sample = output.copyNextSampleBuffer() {
        let second = Int64(CMSampleBufferGetPresentationTimeStamp(sample).seconds.rounded(.down))
        buckets[second, default: 0] += Int64(CMSampleBufferGetTotalSampleSize(sample) * 8)
      }
    }
    return Int(min(Int64(Int.max), buckets.values.max() ?? 0))
  }

  private func isFastStart(_ url: URL) throws -> Bool {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let fileSize = try handle.seekToEnd()
    var offset: UInt64 = 0
    var moovOffset: UInt64?
    var mdatOffset: UInt64?
    while offset + 8 <= fileSize {
      try handle.seek(toOffset: offset)
      guard let header = try handle.read(upToCount: 16), header.count >= 8 else { return false }
      let size32 = UInt64(header.uint32(at: 0))
      let type = String(data: header[4..<8], encoding: .ascii) ?? ""
      let atomSize: UInt64
      if size32 == 1 {
        guard header.count >= 16 else { return false }
        atomSize = header.uint64(at: 8)
      } else if size32 == 0 {
        atomSize = fileSize - offset
      } else {
        atomSize = size32
      }
      guard atomSize >= 8, offset + atomSize <= fileSize else { return false }
      if type == "moov" { moovOffset = offset }
      if type == "mdat" { mdatOffset = offset }
      offset += atomSize
    }
    guard let moovOffset, let mdatOffset else { return false }
    return moovOffset < mdatOffset
  }
}

private extension FourCharCode {
  var fourCC: String {
    let bytes: [UInt8] = [
      UInt8((self >> 24) & 0xff),
      UInt8((self >> 16) & 0xff),
      UInt8((self >> 8) & 0xff),
      UInt8(self & 0xff),
    ]
    return String(bytes: bytes, encoding: .ascii) ?? ""
  }
}

private extension Data {
  func uint32(at offset: Int) -> UInt32 {
    self[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
  }

  func uint64(at offset: Int) -> UInt64 {
    self[offset..<(offset + 8)].reduce(0) { ($0 << 8) | UInt64($1) }
  }
}
