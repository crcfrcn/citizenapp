// 验证iOS文件保护、原生CAS、推送环境及真实媒体范围和转码。 / Verify iOS file protection, native CAS, push environment and real media scope and transcoding.

import Darwin
import AVFoundation
import CoreVideo
import Flutter
import UIKit
import XCTest
import CitizenSDK
@testable import Runner

class RunnerTests: XCTestCase {
  func testChatOpenKeepsOnlyWakeFields() {
    let id = String(repeating: "a", count: 64)
    XCTAssertEqual(
      ChatNotificationOpens.payload(["event": "chat_wake", "notice_id": id, "aps": [:]]),
      ["event": "chat_wake", "notice_id": id]
    )
    XCTAssertNil(ChatNotificationOpens.payload(["event": "chat_wake", "notice_id": "bad"]))
    XCTAssertNil(ChatNotificationOpens.payload(["event": "square_post", "notice_id": id]))
  }

  func testSigningOutcomeMatchesSharedContract() throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "signing_outcome", withExtension: "json"))
    let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    XCTAssertEqual(cases.count, 3)

    func bytes(_ value: Any?) throws -> Data {
      let spec = try XCTUnwrap(value as? [String: Int])
      let byte = try XCTUnwrap(spec["byte"].flatMap(UInt8.init(exactly:)))
      return Data(repeating: byte, count: try XCTUnwrap(spec["length"]))
    }

    for vector in cases {
      let fields = try XCTUnwrap(vector["fields"] as? [String: Any])
      let account = try bytes(fields["accountId"])
      let hash = try bytes(fields["payloadHash"])
      let result: [String: Any]
      if let signature = fields["signature"] {
        result = completedSigningMessage(account: account, hash: hash, signature: try bytes(signature))
      } else {
        result = try signingOutcomeMessage(.externalPending(
          accountID: account, payloadHash: hash, transport: .qrV1,
          expiresAt: try XCTUnwrap((fields["expiresAt"] as? String).flatMap { UInt64($0) }),
          sessionID: try XCTUnwrap(fields["sessionId"] as? String),
          transportRequest: try XCTUnwrap(fields["transportRequest"] as? String)
        ))
      }
      XCTAssertEqual(Set(result.keys), Set(fields.keys))
      for (key, expected) in fields {
        if let text = expected as? String {
          XCTAssertEqual(result[key] as? String, text, key)
        } else {
          XCTAssertEqual((result[key] as? FlutterStandardTypedData)?.data, try bytes(expected), key)
        }
      }
    }
  }

  func testSdkPublicResourcesAndPurposeStayOwnedBySdk() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sdk-contract-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let sdk = try CitizenSdk.open(modules: .qr, storageRoot: root)
    defer { try? sdk.close() }
    XCTAssertTrue([1, 2].contains(try CitizenSdk.defaultAccountDerivation().rawValue))
    XCTAssertEqual(try sdk.capabilities().statuses.count, 10)
    let account = Data(repeating: 7, count: 32)
    let text = try sdk.qrEncodeAccountID(account)
    XCTAssertEqual(try sdk.parseForPurpose(text, purpose: .coldAccountImport).document.kind, 5)
    let encoder = try sdk.qrEncoder(text)
    XCTAssertFalse(try encoder.next().text.isEmpty)
    encoder.close(); encoder.close()
    XCTAssertThrowsError(try encoder.next())
    XCTAssertThrowsError(try sdk.parseForPurpose("invalid", purpose: .coldAccountImport))
  }



  func testChatStorageRequiresVerifiedFileProtection() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("chat-protection-" + UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    #if targetEnvironment(simulator)
    // 模拟器不提供设备文件保护；生产校验必须拒绝放行。 / The simulator does not provide device file protection; production verification must be refused to release.
    XCTAssertThrowsError(try ChatStorageChannel.protectOwnedData(root))
    XCTAssertNil(try manager.attributesOfItem(atPath: root.path)[.protectionKey])
    #else
    try ChatStorageChannel.protectOwnedData(root)
    XCTAssertEqual(try manager.attributesOfItem(atPath: root.path)[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
    #endif
    XCTAssertEqual((try manager.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
  }

  func testChatProtectionToleratesOnlyDisappearedNonDatabaseChild() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("chat-enumeration-" + UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let temporary = root.appendingPathComponent("attachment.part")
    try Data().write(to: temporary)
    let child = try XCTUnwrap(manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
    try manager.removeItem(at: temporary)
    try ChatStorageChannel.protectDataChild(child) { _ in throw CocoaError(.fileNoSuchFile) }

    let database = root.appendingPathComponent("chat.isar")
    XCTAssertThrowsError(try ChatStorageChannel.protectDataChild(database) { _ in
      throw CocoaError(.fileNoSuchFile)
    }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileNoSuchFile) }

    XCTAssertThrowsError(try ChatStorageChannel.protectDataChild(child) { _ in
      throw CocoaError(.fileWriteNoPermission)
    }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission) }

    try manager.createSymbolicLink(at: temporary, withDestinationURL: database)
    XCTAssertThrowsError(try ChatStorageChannel.protectDataChild(child) { _ in
      throw CocoaError(.fileNoSuchFile)
    }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileNoSuchFile) }
  }



  func testStoreRegistrationAndCountryUseOfficialIdentifiers() {
    XCTAssertEqual(AppDelegate.appStoreId(["AppStoreId":"6800953222"]), "6800953222")
    XCTAssertNil(AppDelegate.appStoreId([:]))
    XCTAssertNil(AppDelegate.appStoreId(["AppStoreId":"https://example.invalid"]))
    XCTAssertEqual(AppDelegate.storeCountry("USA"), "US")
    XCTAssertEqual(AppDelegate.storeCountry("FRA"), "FR")
    XCTAssertEqual(AppDelegate.storeCountry("CHN"), "CN")
    XCTAssertEqual(AppDelegate.storeCountry("GBR"), "GB")
    XCTAssertNil(AppDelegate.storeCountry("INVALID"))
  }

  func testNativeRangeUsesBoundedLengthAndExactTail() {
    XCTAssertEqual(SquareRangeLoader.count(offset:0,requested:3_000_000_000,total:3_000_000_000),524288)
    XCTAssertEqual(SquareRangeLoader.count(offset:524288,requested:524288,total:600000),75712)
    XCTAssertEqual(SquareRangeLoader.count(offset:600000,requested:1,total:600000),0)
    XCTAssertEqual(SquareRangeLoader.count(offset:-1,requested:1,total:600000),0)
    XCTAssertEqual(SquareRangeLoader.count(offset:20,requested:10,total:100),10)
  }


  private func videoFixture() async throws -> URL {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    var completed = false
    defer { if !completed { try? FileManager.default.removeItem(at: file) } }
    let writer = try AVAssetWriter(outputURL:file,fileType:.mp4)
    defer { if !completed { writer.cancelWriting() } }
    let input = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,
      AVVideoWidthKey:64,AVVideoHeightKey:64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,
      sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String:64,kCVPixelBufferHeightKey as String:64])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime:.zero)
    var pixel: CVPixelBuffer?
    XCTAssertEqual(CVPixelBufferCreate(nil,64,64,kCVPixelFormatType_32BGRA,nil,&pixel),kCVReturnSuccess)
    let buffer = try XCTUnwrap(pixel)
    CVPixelBufferLockBaseAddress(buffer,[])
    memset(CVPixelBufferGetBaseAddress(buffer),0,CVPixelBufferGetDataSize(buffer))
    CVPixelBufferUnlockBaseAddress(buffer,[])
    let deadline = Date().addingTimeInterval(10)
    for index in 0..<2 {
      while !input.isReadyForMoreMediaData {
        guard writer.status == .writing, Date() < deadline else {
          throw NSError(domain: "NativeVideoFixture", code: 1)
        }
        try await Task.sleep(nanoseconds:1_000_000)
      }
      XCTAssertTrue(adaptor.append(buffer,withPresentationTime:CMTime(value:Int64(index),timescale:5)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status,.completed)
    guard writer.status == .completed else { throw NSError(domain: "NativeVideoFixture", code: 2) }
    completed = true
    return file
  }

  func testNativeResourceLoaderReadsValidatedVideo() async throws {
    let file = try await videoFixture()
    defer { try? FileManager.default.removeItem(at:file) }
    let bytes = try Data(contentsOf:file)
    var reads = 0
    let loader = SquareRangeLoader(total:Int64(bytes.count)) { offset,count,reply in
      reads += 1
      XCTAssertGreaterThan(count,0)
      XCTAssertLessThanOrEqual(count,524288)
      XCTAssertLessThanOrEqual(offset + Int64(count),Int64(bytes.count))
      reply(.success(bytes.subdata(in:Int(offset)..<Int(offset)+count)))
    }
    let asset = AVURLAsset(url:URL(string:"citizenmedia://native-test/video")!)
    asset.resourceLoader.setDelegate(loader,queue:.main)
    let duration = try await asset.load(.duration)
    XCTAssertGreaterThan(CMTimeGetSeconds(duration),0)
    XCTAssertGreaterThan(reads,0)
    asset.cancelLoading()
    loader.close()
  }

  func testTopupNativeLogAcceptsOnlyFixedPhases() {
    for state in [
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
    ] {
      XCTAssertTrue(AppDelegate.logTopupPhase(state))
    }
    for value in [NSNull(), "", "synthetic-private", ["state": "connect_ready", "url": "synthetic-private"], true, 1] as [Any] {
      XCTAssertFalse(AppDelegate.logTopupPhase(value))
    }
  }

  func testTopupProbeLogsOnlyValidatedStagesAndRPCIds() {
    let id = String(repeating: "a", count: 32)
    XCTAssertTrue(AppDelegate.logTopupProbe([
      "rpc_id": id, "state": "published", "elapsed_ms": 11,
    ]))
    XCTAssertFalse(AppDelegate.logTopupProbe([
      "rpc_id": id, "state": "reply_received", "elapsed_ms": 12, "payload": "fixture",
    ]))
    XCTAssertFalse(AppDelegate.logTopupProbe([
      "rpc_id": "wrong-id", "state": "published", "elapsed_ms": 11,
    ]))
  }

  func testTopupCallbackMatchesOnlyOwnedSchemeAndHost() {
    for text in ["citizenapp://topup", "CITIZENAPP://TOPUP?request=public"] {
      XCTAssertTrue(AppDelegate.isTopupCallback(URL(string: text)!))
    }
    for text in ["https://topup", "citizenapp://topup.example", "other://topup", "citizenapp:topup"] {
      XCTAssertFalse(AppDelegate.isTopupCallback(URL(string: text)!))
    }
  }

  func testPackageInfoRejectsMalformedVersionTypes() {
    let info = AppDelegate.packageInfo(infoDictionary: ["CFBundleShortVersionString": 3, "CFBundleVersion": "invalid"], bundleIdentifier: "test.public")
    XCTAssertEqual(info["versionName"] as? String, "")
    XCTAssertEqual(info["versionCode"] as? Int, 0)
    XCTAssertEqual(info["packageName"] as? String, "test.public")
  }

  /// 真实硬件HEVC转码、封面和成品检查；合成视频与输出只存在本测试临时目录。 / Real hardware HEVC transcoding, cover and finished product inspection; synthetic video and output only exist in this test temporary directory.
  func testPerformanceMediaTranscode() async throws {
    let transcoder = SquareVideoTranscoder()
    guard transcoder.capabilities().values.allSatisfy({ $0 }) else { throw XCTSkip("须具备真实HEVC硬件编解码能力") }
    let input = try await videoFixture()
    defer { try? FileManager.default.removeItem(at: input) }
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { transcoder.cancel(); try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("output.mp4")
        let cover = directory.appendingPathComponent("cover.jpg")
        var arguments = squareVideoArguments()
        arguments["input_path"] = input.path; arguments["output_path"] = output.path; arguments["cover_path"] = cover.path
        let request = try SquareVideoRequest(arguments: arguments)
        let finished = expectation(description: "真实媒体转码结束")
        transcoder.transcode(request) { result in
          switch result {
          case .success:
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: cover.path))
          case .failure: XCTFail("真实媒体转码失败")
          }
          finished.fulfill()
        }
        wait(for: [finished], timeout: 180)
      } catch { XCTFail("合成媒体转码准备失败") }
    }
  }

  func testPackageInfoUsesInstalledBundleVersion() {
    let info = AppDelegate.packageInfo(
      infoDictionary: [
        "CFBundleShortVersionString": "1.2.3",
        "CFBundleVersion": "456",
      ],
      bundleIdentifier: "com.crcfrcn.citizenapp"
    )
    XCTAssertEqual(info["packageName"] as? String, "com.crcfrcn.citizenapp")
    XCTAssertEqual(info["versionName"] as? String, "1.2.3")
    XCTAssertEqual(info["versionCode"] as? Int, 456)
  }

  func testSquareVideoRequestAcceptsOnlyCanonicalEnvelope() throws {
    let request = try SquareVideoRequest(arguments: squareVideoArguments())
    XCTAssertEqual(request.videoWidth, 854)
    XCTAssertEqual(request.audioSampleRate, 48_000)
    XCTAssertEqual(request.keyframeSecs, 2)
    XCTAssertEqual(request.videoMaxBytes, 12 * 1024 * 1024)
    XCTAssertEqual(request.coverBytes, 120 * 1024)

    var boundary = squareVideoArguments()
    boundary["video_max_bytes"] = Int64(3) * 1024 * 1024 * 1024
    XCTAssertEqual(try SquareVideoRequest(arguments: boundary).videoMaxBytes, Int64(3) * 1024 * 1024 * 1024)
    boundary["video_max_bytes"] = Int64(3) * 1024 * 1024 * 1024 + 1
    XCTAssertThrowsError(try SquareVideoRequest(arguments: boundary))

    var invalid = squareVideoArguments()
    invalid["audio_sample_rate"] = 44_100
    XCTAssertThrowsError(try SquareVideoRequest(arguments: invalid))
  }

  func testSquareMediaCapabilitiesAlwaysContainFailClosedFlags() {
    let capabilities = SquareVideoTranscoder().capabilities()
    XCTAssertEqual(Set(capabilities.keys), Set(["can_encode_hevc", "can_decode_hevc"]))
  }

  func testApnsEnvironmentUsesEmbeddedProvisioningProfile() throws {
    XCTAssertEqual(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: provisioningProfile(environment: "development"),
        hasAppStoreReceipt: false
      ),
      "sandbox"
    )
    XCTAssertEqual(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: provisioningProfile(environment: "production"),
        hasAppStoreReceipt: false
      ),
      "production"
    )
    XCTAssertThrowsError(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: provisioningProfile(environment: "sandbox"),
        hasAppStoreReceipt: false
      )
    )
    XCTAssertThrowsError(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: provisioningProfile(environment: nil),
        hasAppStoreReceipt: false
      )
    )
  }

  func testApnsEnvironmentUsesProductionOnlyForStoreReceiptWithoutProfile() throws {
    XCTAssertEqual(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: nil,
        hasAppStoreReceipt: true
      ),
      "production"
    )
    XCTAssertThrowsError(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: nil,
        hasAppStoreReceipt: false
      )
    )
    XCTAssertThrowsError(
      try AppDelegate.apnsEnvironment(
        provisioningProfileData: Data("not-a-profile".utf8),
        hasAppStoreReceipt: true
      )
    )
  }

  private func provisioningProfile(environment: String?) -> Data {
    let environmentEntry = environment.map {
      "<key>aps-environment</key><string>\($0)</string>"
    } ?? ""
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
      <key>Entitlements</key><dict>\(environmentEntry)</dict>
    </dict></plist>
    """
    var profile = Data([0xff, 0x00, 0x01])
    profile.append(Data(plist.utf8))
    profile.append(Data([0x00, 0xfe]))
    return profile
  }

  private func squareVideoArguments() -> [String: Any] {
    [
      "input_path": "/tmp/input.mov",
      "output_path": "/tmp/output.mp4",
      "cover_path": "/tmp/cover.png",
      "video_width": 854,
      "video_height": 480,
      "video_bitrate": 386_000,
      "video_peak_bitrate": 675_000,
      "audio_bitrate": 64_000,
      "audio_sample_rate": 48_000,
      "video_frame_rate": 30,
      "keyframe_secs": 2,
      "video_max_seconds": 180,
      "video_max_bytes": 12 * 1024 * 1024,
      "cover_dimension": 540,
      "cover_quality": 70,
      "cover_bytes": 120 * 1024,
    ]
  }

  func testStorageChannelRegistersBackgroundQueueAndRejectsInvalidArgumentsThere() {
    let messenger = StorageTestMessenger()
    let channel = SystemProtectedDataChannel(binaryMessenger: messenger)
    XCTAssertTrue(messenger.registeredQueue === messenger.queue)
    let finished = expectation(description: "后台存储通道回执")
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let request = codec.encode(FlutterMethodCall(methodName: "compareRecords", arguments: [:]))
    messenger.deliver(request) { reply in
      XCTAssertFalse(Thread.isMainThread)
      let error = codec.decodeEnvelope(reply!) as? FlutterError
      XCTAssertEqual(error?.code, "system_protection_unavailable")
      finished.fulfill()
    }
    wait(for: [finished], timeout: 2)
    withExtendedLifetime(channel) {}
  }

  func testNativeRecordLockWaitLeavesMainThreadResponsiveAndCommitsAfterRelease() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let descriptor = open(root.appendingPathComponent("identity.json.lock").path, O_RDWR | O_CREAT, 0o600)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    guard descriptor >= 0 else { return }
    defer { _ = flock(descriptor, LOCK_UN); close(descriptor) }
    XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
    let entered = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
    let results = RecordCasResults()
    DispatchQueue.global().async {
      entered.signal()
      do {
        results.append(success: try SystemProtectedDataChannel.compareRecordFile(root: root,
          name: "identity.json", expected: nil, next: "{\"record\":\"synthetic\"}"), error: nil)
      } catch { results.append(success: false, error: error) }
      finished.signal()
    }
    XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(finished.wait(timeout: .now() + 0.1), .timedOut)
    let heartbeat = expectation(description: "文件锁等待期间主线程响应")
    DispatchQueue.main.async { heartbeat.fulfill() }
    wait(for: [heartbeat], timeout: 1)
    XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
    XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(results.errors.count, 0)
    XCTAssertEqual(results.successes, [true])
    let committed = "{\"record\":\"synthetic\"}"
    XCTAssertFalse(try SystemProtectedDataChannel.compareRecordFile(root: root,
      name: "identity.json", expected: nil, next: "{}"))
    XCTAssertTrue(try SystemProtectedDataChannel.compareRecordFile(root: root,
      name: "identity.json", expected: committed, next: "{}"))
  }

  func testSystemProtectedFilesReadBackProtectionAndPermissions() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let file = root.appendingPathComponent("record.json")
    try Data("public-record".utf8).write(to: file)
    try SystemProtectedDataChannel.protect(root)
    try SystemProtectedDataChannel.protect(file)
    XCTAssertEqual((try manager.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    let attributes = try manager.attributesOfItem(atPath: file.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
    XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
  }

  func testSystemProtectionRejectsLinksAndForeignDatabaseDirectory() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let file = root.appendingPathComponent("record")
    try Data([1]).write(to: file)
    let link = root.appendingPathComponent("link")
    try manager.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try SystemProtectedDataChannel.protect(link))
    XCTAssertThrowsError(try SystemProtectedDataChannel.protectUserDatabase(root.path))
    XCTAssertEqual(try Data(contentsOf: file), Data([1]))
  }

  func testNativeRecordCasSerializesConcurrentWritersAndRejectsStaleSnapshots() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let results = RecordCasResults()
    DispatchQueue.concurrentPerform(iterations: 2) { index in
      do {
        let success = try SystemProtectedDataChannel.compareRecordFile(root: root, name: "identity.json", expected: nil,
          next: "{\"record\":\"" + String(index) + "\"}")
        results.append(success: success, error: nil)
      } catch { results.append(success: false, error: error) }
    }
    XCTAssertEqual(results.errors.count, 0)
    XCTAssertEqual(results.successes.filter { $0 }.count, 1)
    let committed = try String(contentsOf: root.appendingPathComponent("identity.json"), encoding: .utf8)
    XCTAssertFalse(try SystemProtectedDataChannel.compareRecordFile(root: root, name: "identity.json", expected: nil, next: "{}"))
    XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("identity.json"), encoding: .utf8), committed)
  }
  func testRegistrationRecordCasProtectsAndRejectsUnknownOrStaleNames() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    XCTAssertTrue(try SystemProtectedDataChannel.compareRecordFile(root: root, name: "registration.json", expected: nil, next: "{\"context\":\"chain-execution-checkpoint\"}"))
    XCTAssertFalse(try SystemProtectedDataChannel.compareRecordFile(root: root, name: "registration.json", expected: nil, next: "{}"))
    let record = root.appendingPathComponent("registration.json")
    XCTAssertEqual(try manager.attributesOfItem(atPath: record.path)[.posixPermissions] as? Int, 0o600)
    XCTAssertTrue(try record.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    XCTAssertThrowsError(try SystemProtectedDataChannel.compareRecordFile(root: root, name: "unknown.json", expected: nil, next: "{}"))
    XCTAssertThrowsError(try SystemProtectedDataChannel.compareRecordFile(root: root, name: "registration.json.part", expected: nil, next: "{}"))
    XCTAssertThrowsError(try SystemProtectedDataChannel.compareRecordFile(root: root, name: "../registration.json", expected: nil, next: "{}"))
  }



}

private final class RecordCasResults: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var successes: [Bool] = []
  private(set) var errors: [Error] = []
  func append(success: Bool, error: Error?) {
    lock.lock(); defer { lock.unlock() }
    successes.append(success)
    if let error { errors.append(error) }
  }
}

/// 只模拟Flutter消息调度；存储算法仍调用生产实现，夹具不触及正式记录目录。 / Only simulate Flutter message scheduling; the storage algorithm still calls the production implementation, and fixtures does not touch the official record directory.
private final class StorageTestQueue: NSObject, FlutterTaskQueue {
  let executor = DispatchQueue(label: "citizenapp.storage.tests")
}

private final class StorageTestMessenger: NSObject, FlutterBinaryMessenger {
  let queue = StorageTestQueue()
  var registeredQueue: FlutterTaskQueue?
  private var handler: FlutterBinaryMessageHandler?
  func makeBackgroundTaskQueue() -> FlutterTaskQueue { queue }
  func send(onChannel channel: String, message: Data?) {}
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {}
  func setMessageHandlerOnChannel(_ channel: String,
      binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection {
    self.handler = handler
    return 1
  }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?,
      taskQueue: FlutterTaskQueue?) -> FlutterBinaryMessengerConnection {
    registeredQueue = taskQueue
    self.handler = handler
    return 1
  }
  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) { handler = nil }
  func deliver(_ message: Data, reply: @escaping FlutterBinaryReply) {
    guard let handler else { XCTFail("存储通道未注册"); return }
    if let background = registeredQueue as? StorageTestQueue {
      background.executor.async { handler(message, reply) }
    } else {
      DispatchQueue.main.async { handler(message, reply) }
    }
  }
}
