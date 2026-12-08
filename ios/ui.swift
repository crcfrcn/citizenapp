// 驱动隔离UI宿主验证已安装App导航、身份、聊天和交易等设备场景。 / Driver isolation UI host verification has installed App navigation, identity, chat, transaction and other device scenarios.

#if UI_TEST_HOST
import UIKit

/// Xcode UI 测试协议要求测试 bundle 关联一个 App target；本隔离宿主只承载 xctrunner， / The Xcode UI test protocol requires the test bundle to associate an App target; this isolated host only carries xctrunner,
/// bundle id 与正式 CitizenApp 完全不同，测试过程不得构建、安装或覆盖 `ios.citizenapp`。 / The bundle id is completely different from the official CitizenApp, and the test process must not build, install or overwrite `ios.citizenapp`.
@main
final class RunnerUITestHostAppDelegate: UIResponder, UIApplicationDelegate {}
#else
import XCTest
import UIKit

/// 只读页面匹配规则；只处理内存语义，不保存金额、标题或正文。 / Read-only page matching rules; only handle memory semantics, do not save the amount, title or body.
private enum ReadOnlySurface {
  // 标记可与条文合并；必须是完整词边界，不能把“不可修改条款列表”等元数据当标记。 / Marks can be merged with articles; they must be complete word boundaries, and metadata such as "list of non-modifiable clauses" cannot be used as tags.
  static let immutableLabelPattern = "(?s)(?:^|.*\\s)不可修改条款(?:$|\\s.*)"

  /// 展开本节新增的文本才属于待验条文；原页标题、元数据和折叠控件不算正文。 / Expand the new text in this section to be checked; the original page title, metadata and folding controls are not counted as the text.
  static func articleContent(before: Set<String>, after: [String]) -> [String] {
    let controls: Set<String> = ["不可修改条款", "展开本章", "收起本章", "展开本节", "收起本节"]
    var seen = Set<String>()
    return after.flatMap { $0.components(separatedBy: .newlines) }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && !before.contains($0) && !controls.contains($0) && seen.insert($0).inserted }
  }
}

/// 对设备中已经安装的 Release CitizenApp 做黑盒验收。 / Do black box acceptance of the Release CitizenApp installed in the device.
///
/// 本 target 不依赖 Runner target，也不参与目标 App 安装；它只用独立 xctrunner 启动 / This target does not rely on Runner target and does not participate in the installation of the target App; it only starts with independent xctrunner.
/// `ios.citizenapp`。因此测试失败、Runner 清理或重新运行都不得改变 CitizenApp 数据容器。 / `ios.citizenapp`. Therefore, test failure, Runner cleanup or rerun must not change the CitizenApp data container.
final class RunnerUITests: XCTestCase {
  private let targetBundleIdentifier = "ios.citizenapp"


  /// 仅验证既有启动门禁及重启恢复；不建立钱包或提交首次设备登记。 / Only verify the existing activation of access control and restart recovery; do not establish a wallet or submit the first device registration.
  func testStartupGateSurvivesRelaunch() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    let gate = walletGateCreate(in: app).waitForExistence(timeout: 3)
    if !gate { try requireMainNavigation(in: app) }
    app.terminate(); app.launch()
    if gate { XCTAssertTrue(walletGateCreate(in: app).waitForExistence(timeout: 10)) }
    else { try requireMainNavigation(in: app) }
  }

  /// 只切换交易页本地付款源；不改变SDK默认身份，不填写或提交交易。 / Only switch the local payment source of the transaction page; do not change the default identity of SDK, do not fill in or submit transactions.
  func testTradeWalletSelectionReturnsToEmptyForm() throws {
    let app = try openExistingAccountServices()
    let trade = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "交易", "Tab ")).firstMatch
    XCTAssertTrue(trade.waitForExistence(timeout: 10)); trade.tap()
    for index in [0, 1, 0] {
      let picker = app.buttons["选择交易钱包"]
      XCTAssertTrue(picker.waitForExistence(timeout: 10)); picker.tap()
      XCTAssertTrue(hotAccountBadges(in: app).firstMatch.waitForExistence(timeout: 10))
      let rows = hotAccountBadges(in: app).allElementsBoundByIndex.filter { $0.isHittable }
      guard rows.count >= 2 else { throw XCTSkip("须预置两个可见热账户") }
      let selectedIndex = rows[index].label.split(whereSeparator: { $0.isWhitespace }).first!
      rows[index].tap()
      let source = app.buttons["选择交易钱包"]
      let sourceMatches = NSPredicate { _, _ in (source.value as? String) == "当前付款账户：\(selectedIndex)" }
      XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: sourceMatches, object: nil)], timeout: 10) == .completed,
        "交易页实际付款源须与点选账户一致")
      XCTAssertTrue(app.textFields["请输入账户"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.textFields["请输入金额"].exists)
      for label in ["请输入账户", "请输入金额"] {
        let field = app.textFields[label]
        let value = field.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue, "交易输入必须为空")
      }
    }
  }

  func testScannerReturnsToEmptyForm() throws {
    let app = try openExistingAccountServices()
    let trade = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "交易", "Tab ")).firstMatch
    XCTAssertTrue(trade.waitForExistence(timeout: 10)); trade.tap()
    let scanner = app.buttons["扫码填入收款地址"]
    XCTAssertTrue(scanner.waitForExistence(timeout: 10)); scanner.tap()
    let back = app.buttons.matching(NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 10), "须预置相机权限；测试不自动授权")
    back.tap()
    XCTAssertTrue(app.textFields["请输入账户"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.textFields["请输入金额"].exists)
  }

  /// 验证聊天前后台恢复界面；不把本地页面出现当作服务端连接或消息送达证明。 / Verify the background recovery interface before chatting; do not regard the local page as a server connection or message delivery certificate.
  func testChatResumesWithoutSending() throws {
    let app = try openExistingAccountServices()
    chatTab(in: app).tap()
    func ready() {
      XCTAssertTrue(app.buttons["新建"].waitForExistence(timeout: 30), "聊天列表实际结构未就绪")
      let loading = app.staticTexts["正在读取本地会话"]
      XCTAssertTrue(loading.waitForNonExistence(timeout: 30))
      XCTAssertFalse(app.staticTexts["聊天暂时无法使用，请稍后重试"].exists)
      XCTAssertFalse(app.staticTexts["验证并准备聊天与通讯录密钥"].exists)
    }
    ready(); XCUIDevice.shared.press(.home); app.activate()
    XCTAssertTrue(chatTab(in: app).waitForExistence(timeout: 10)); ready()
  }

  /// XCTest负责记录原始指标；本轮没有固定设备基线，不设任意回归阈值。 / XCTest is responsible for recording the original indicators; there is no fixed equipment baseline in this round, and there is no arbitrary regression testing threshold.
  func testPerformanceLaunch() {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)]) {
      app.launch(); XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30)); app.terminate()
    }
  }

  func testPerformanceCreatorEntry() throws {
    let app = try openExistingAccountServices()
    let options = XCTMeasureOptions(); options.invocationOptions = [.manuallyStart, .manuallyStop]
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app)], options: options) {
      app.terminate()
      do { _ = try openExistingAccountServices() } catch { XCTFail("须预置既有隔离账户"); return }
      let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "创作者")).firstMatch
      XCTAssertTrue(entry.waitForExistence(timeout: 10))
      startMeasuring(); let started = ProcessInfo.processInfo.systemUptime; entry.tap()
      let surface = app.descendants(matching: .any).matching(NSPredicate(format:
        "label CONTAINS %@", "我的创作者会员")).firstMatch
      XCTAssertTrue(surface.waitForExistence(timeout: 1), "创作者内容未就绪")
      XCTAssertLessThanOrEqual(ProcessInfo.processInfo.systemUptime - started, 1, "点击至内容就绪须在1秒内")
      stopMeasuring()
    }
  }

  func testPerformanceWalletScroll() throws {
    let app = try openExistingWallet()
    guard observedHotAccountIndices(in: app).count >= 20 else { throw XCTSkip("须预置至少20个已有账户的长列表") }
    let options = XCTMeasureOptions(); options.invocationOptions = [.manuallyStart, .manuallyStop]
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app)], options: options) {
      app.terminate()
      do { _ = try openExistingWallet() } catch { XCTFail("既有钱包不可用"); return }
      XCTAssertTrue(hotAccountBadges(in: app).firstMatch.waitForExistence(timeout: 10))
      startMeasuring(); app.swipeUp(); stopMeasuring()
      XCTAssertTrue(hotAccountBadges(in: app).firstMatch.exists)
    }
  }

  /// 测试只打开空输入面板并结束；真实助记词和设备认证由用户在测试结束后填写。 / The test only opens the empty input panel and ends; the real mnemonic phrase and device authentication are filled in by the user after the test.
  func testOpenAddNextAccount() throws { try openAddAccount("添加下一个账户", stage: "next") }
  func testOpenAddSpecifiedAccount() throws { try openAddAccount("添加指定账户", stage: "specified") }

  /// 编号取自SDK已展示的下一个序号；测试只填写公开编号，不读写助记词或密码。 / The number is taken from the next serial number displayed by the SDK; the test only fills in the public number and does not read or write the mnemonic phrase or password.
  func testOpenAddSpecifiedSingleAccount() throws { try openSpecifiedAccounts(count: 1) }
  func testOpenAddSpecifiedMultipleAccounts() throws { try openSpecifiedAccounts(count: 2) }

  private func nextAccountIndex(in app: XCUIApplication) throws -> Int {
    let hint = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "将派生 //")).firstMatch
    guard hint.waitForExistence(timeout: 10),
          let index = Int(hint.label.replacingOccurrences(of: "将派生 //", with: "")),
          (1...1989).contains(index) else {
      throw NSError(domain: "WalletAppendUITest", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "未取得有效的下一个账户序号"])
    }
    return index
  }

  private func openSpecifiedAccounts(count: Int) throws {
    try openAddAccount("添加下一个账户", stage: "index_read")
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    let first = try nextAccountIndex(in: app)
    guard first + count - 1 <= 1989 else { throw XCTSkip("剩余编号不足本批验收") }
    // 重新启动清空刚打开的空表单；尚未交给用户输入，不能在用户填写后执行本方法。 / Restart to empty the blank form that has just been opened; if it has not been handed over to the user for input, this method cannot be executed after the user fills in.
    try openAddAccount("添加指定账户", stage: "specified_prepare")
    let field = app.textFields.matching(NSPredicate(format: "label CONTAINS %@", "账户序号")).firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), "未找到公开账户序号输入框")
    // Flutter的字段语义框包含底部帮助文字；点击上部输入区并确认键盘出现后才输入公开编号。 / The field semantic box of Flutter contains the help text at the bottom; click the upper input area and confirm that the keyboard appears before entering the public number.
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
    guard app.keyboards.firstMatch.waitForExistence(timeout: 10) else {
      throw NSError(domain: "WalletAppendUITest", code: 2,
          userInfo: [NSLocalizedDescriptionKey: "账户序号输入框未获得键盘焦点"])
    }
    field.typeText(String(first))
    if count > 1 {
      // 必须实际点系统键盘空格键，不能靠整串注入掩盖数字键盘缺少分隔键的问题。 / You must actually click the space bar on the system keyboard, and you can't cover up the problem of the lack of dividing keys in the numeric keyboard by injecting the whole string.
      let space = app.keyboards.keys.matching(NSPredicate(format:
        "label IN %@ OR identifier IN %@", ["space", "空格"], ["space", "空格"])).firstMatch
      XCTAssertTrue(space.waitForExistence(timeout: 5), "编号键盘必须提供空格键")
      for index in (first + 1)..<(first + count) {
        space.tap()
        field.typeText(String(index))
      }
    }
    XCTAssertEqual(field.value as? String,
        (first..<(first + count)).map(String.init).joined(separator: " "), "公开账户编号应保留分隔空格")
    NSLog("WALLET_APPEND_UI stage=specified_ready count=%d next_index=%d", count, first)
  }


  private func openAddAccount(_ mode: String, stage: String) throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    let my = app.buttons.matching(NSPredicate(format:
      "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")).firstMatch
    XCTAssertTrue(my.waitForExistence(timeout: 10))
    my.tap()
    let wallet = app.descendants(matching: .any).matching(NSPredicate(format:
      "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)", "钱包", "钱包", "管理账户")).firstMatch
    XCTAssertTrue(wallet.waitForExistence(timeout: 10))
    wallet.tap()
    let add = app.buttons.matching(NSPredicate(format: "label == %@", "添加账户 / 导入冷钱包")).firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 10))
    add.tap()
    let choice = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", mode)).firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 10))
    choice.tap()
    let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "确认添加")).firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    if mode == "添加下一个账户" {
      NSLog("WALLET_APPEND_UI stage=%@ form_ready=1 next_index=%d", stage, try nextAccountIndex(in: app))
    } else { NSLog("WALLET_APPEND_UI stage=%@ form_ready=1", stage) }
  }

  /// 只把当前冷账户带到既有公民注册面板，确认和外部签名由用户完成。 / Only bring the current cold account to the existing citizen registration panel, and the confirmation and external signature are completed by the user.
  /// 停在确认前，避免测试结束产生已过期请求或保存签名二维码。 / Stop before confirmation to avoid generating expired requests or saving the signed QR code at the end of the test.
  func testPrepareCurrentColdAccountCidRegistration() throws {
    #if targetEnvironment(simulator)
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    app.buttons.matching(NSPredicate(format:
      "label BEGINSWITH %@ AND label CONTAINS %@", "我的", "Tab ")).firstMatch.tap()
    let identity = app.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS %@ AND label CONTAINS %@", "身份", "注册与查看")).firstMatch
    XCTAssertTrue(identity.waitForExistence(timeout: 10))
    identity.tap()
    let register = app.buttons.matching(NSPredicate(format: "label == %@", "注册")).firstMatch
    XCTAssertTrue(register.waitForExistence(timeout: 10))
    register.tap()
    let citizen = app.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS %@ AND label CONTAINS %@", "公民", "CTZN")).firstMatch
    XCTAssertTrue(citizen.waitForExistence(timeout: 10))
    citizen.tap()
    XCTAssertTrue(app.buttons["确认注册"].waitForExistence(timeout: 10))
    NSLog("CID_REGISTRATION_UI confirmation_ready=1")
    #else
    throw XCTSkip("本轮注册准备仅用于获准的模拟器冷账户")
    #endif
  }

  /// 身份展示验收只比较本机内存中的公民号文本，日志仅记录固定步骤和布尔结果。 / The identity display acceptance only compares the citizen number text in the local memory, and the log only records fixed steps and Boolean results.
  func testIdentityLocalDisplayAndRefresh() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    func exact(_ label: String) -> XCUIElement {
      app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
    func openIdentity() throws {
      dismissPermissionGuideIfNeeded(in: app)
      try requireMainNavigation(in: app)
      let my = app.buttons.matching(NSPredicate(format:
        "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")).firstMatch
      XCTAssertTrue(my.waitForExistence(timeout: 10))
      my.tap()
      let entry = app.descendants(matching: .any).matching(NSPredicate(format:
        "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)", "身份", "身份", "注册与查看")).firstMatch
      XCTAssertTrue(entry.waitForExistence(timeout: 10))
      entry.tap()
      XCTAssertTrue(exact("身份").waitForExistence(timeout: 10))
      XCTAssertFalse(exact("恢复服务").exists)
      XCTAssertFalse(exact("初始化本机聊天设备").exists)
      XCTAssertFalse(app.webViews.firstMatch.exists, "已有公民号的身份查看不能打开真人验证")
    }
    func cidLabel() -> String? {
      // 必须取实际号码所在行，不能把空卡片的“公民号”标题误当成持久化数据。 / The line where the actual number is located must be taken, and the title of the "citizen number" of the empty card should not be mistaken for persistent data.
      let fields = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", "公民号")).allElementsBoundByIndex
      for field in fields {
        let lines = field.label.components(separatedBy: .newlines)
        for index in lines.indices where lines[index] == "公民号" && index + 1 < lines.count {
          let value = lines[index + 1]
          if value.rangeOfCharacter(from: .decimalDigits) != nil { return value }
        }
      }
      return nil
    }
    app.launch()
    try openIdentity()
    // 升级后首次没有完整本地快照时，允许显式刷新建立快照；普通进入不能代替用户刷新。 / When there is no complete local snapshot for the first time after the upgrade, explicit refresh is allowed to establish snapshots; normal entry cannot replace user refresh.
    let hadLocal = cidLabel() != nil
    NSLog("IDENTITY_UI stage=initial cached=%d", hadLocal ? 1 : 0)
    if !hadLocal {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
      start.press(forDuration: 0.1, thenDragTo: end)
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in cidLabel() != nil }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed, "显式刷新后应显示实际公民号")
    }
    let before = cidLabel()
    XCTAssertNotNil(before, "必须读取实际公民号后再比较持久化")
    NSLog("IDENTITY_UI stage=local cid_visible=%d", before == nil ? 0 : 1)
    let back = app.buttons.matching(NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch
    XCTAssertTrue(back.exists)
    back.tap()
    // 返回“我的”后重新打开；不进入注册、换绑或发布动作。 / Return to "My" and reopen it; do not enter the registration, rebinding or publishing action.
    let entry = app.descendants(matching: .any).matching(NSPredicate(format:
      "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)", "身份", "身份", "注册与查看")).firstMatch
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    entry.tap()
    XCTAssertTrue(cidLabel() == before, "重进应复用已保存身份")
    NSLog("IDENTITY_UI stage=reenter unchanged=1")
    app.terminate()
    app.launch()
    try openIdentity()
    XCTAssertTrue(cidLabel() == before, "重启后应恢复已保存身份")
    NSLog("IDENTITY_UI stage=relaunch unchanged=1")
    // 只主动刷新公开身份，不触发交易或发布。 / Only actively refresh the public identity, do not trigger transactions or releases.
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
    start.press(forDuration: 0.1, thenDragTo: end)
    XCTAssertTrue(cidLabel() != nil, "刷新期间仍应保留公民号")
    NSLog("IDENTITY_UI stage=refresh retained=1")
  }

  /// 收款回归只读取方向是否存在；不输出金额、地址、备注或交易身份，不附加画面。 / The incoming-payment regression test checks only whether that direction is present; it outputs no amounts, addresses, memos, or transaction identities, and captures no screenshots.
  func testWalletAndTransactionHistoryContainIncomingRecords() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    func exact(_ label: String) -> XCUIElement {
      app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
    func back() {
      let button = app.buttons.matching(NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      button.tap()
    }
    func hasIncome(_ stage: String) -> Bool {
      XCTAssertTrue(exact("交易记录").waitForExistence(timeout: 10))
      let income = app.descendants(matching: .any).matching(
        NSPredicate(format: "label MATCHES %@", #"(?s).*\+[0-9][0-9,]*\.[0-9]{2}.*"#)).firstMatch
      // 补齐是后台任务；以真实列表收到记录为条件，不把固定等待当成成功。 / Completion is a background task; on the condition that the real list receives records, do not regard fixed waiting as success.
      let present = income.waitForExistence(timeout: 60)
      NSLog("HISTORY_UI stage=%@ incoming=%d", stage, present ? 1 : 0)
      return present
    }
    let transaction = app.buttons.matching(NSPredicate(format:
      "label CONTAINS %@ AND NOT (label CONTAINS %@)", "交易", "选择交易钱包")).firstMatch
    XCTAssertTrue(transaction.waitForExistence(timeout: 20))
    transaction.tap()
    // Flutter 把三个状态与表单合并为同一个语义节点，不存在独立“失败”节点。 / Flutter combines three states and forms into the same semantic node, and there is no independent "failure" node.
    let status = app.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
      "待确认", "已确认", "失败")).firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: 15))
    let frame = status.frame
    app.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: app.frame.maxX - app.frame.width * 0.122,
        dy: frame.maxY - app.frame.width * 0.074)).tap()
    let transactionHasIncome = hasIncome("transaction")
    back()
    let my = app.buttons.matching(NSPredicate(format:
      "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")).firstMatch
    XCTAssertTrue(my.waitForExistence(timeout: 10))
    my.tap()
    let wallet = app.descendants(matching: .any).matching(NSPredicate(format:
      "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)", "钱包", "钱包", "管理账户")).firstMatch
    XCTAssertTrue(wallet.waitForExistence(timeout: 10))
    wallet.tap()
    XCTAssertTrue(exact("我的钱包").waitForExistence(timeout: 10))
    // 热账户与冷账户使用各自实际菜单定位卡片；冷钱包验收不要求热账户存在。 / Hot accounts and cold accounts use their own actual menus to locate cards; cold wallet acceptance does not require the existence of hot accounts.
    // 菜单只作卡片几何锚点，点击卡片正文进入详情，不触发账户修改操作。 / The menu is only a geometric anchor of the card. Click the body of the card to enter the details, and the account modification operation will not be triggered.
    let accountMenu = app.buttons["账户操作"].firstMatch
    let coldMenu = app.buttons.matching(identifier: "Show menu")
    let rowReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      accountMenu.exists || coldMenu.count == 1
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [rowReady], timeout: 10), .completed,
      "未找到热账户或唯一冷钱包卡片")
    let rowMenu = accountMenu.exists ? accountMenu : coldMenu.firstMatch
    app.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: app.frame.width * 0.4, dy: rowMenu.frame.midY)).tap()
    let history = exact("交易记录")
    if !history.isHittable { app.swipeUp() }
    XCTAssertTrue(history.waitForExistence(timeout: 10))
    history.tap()
    let walletHasIncome = hasIncome("wallet")
    back()
    XCTAssertTrue(transactionHasIncome, "交易入口未显示收入，需核对恢复进度或账户前置条件")
    XCTAssertTrue(walletHasIncome, "钱包入口未显示收入，需核对恢复进度或账户前置条件")
  }

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// 正式包本人主页只读验收：背景入口、分类切换、返回和重启。 / Official package personal homepage read-only acceptance: background entrance, classification switching, return and restart.
  /// 不读取身份文本或正文，不附加截图，不触发刷新、写入或交易。 / Do not read the identity text or text, do not attach screenshots, and do not trigger refresh, write or transaction.
  func testOwnProfileLocalNavigationAndRelaunch() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    func category(_ label: String) -> XCUIElement {
      // Flutter TabBar的类别与计数合并为语义标签，平台可能映射为非button元素。 / The categories and counts of Flutter TabBar are combined into semantic labels, and the platform may be mapped to non-button elements.
      // 限定“类别{计数}”前缀内容，避免把帖子正文中的同名词误作分类入口。 / Limit the prefix content of "category {count}" to avoid mistakening the same noun in the body of the post as the classification entrance.
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", label + "{")).firstMatch
    }
    func openProfile() throws {
      dismissPermissionGuideIfNeeded(in: app)
      try requireMainNavigation(in: app)
      let my = app.buttons.matching(NSPredicate(format:
        "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")).firstMatch
      XCTAssertTrue(my.waitForExistence(timeout: 10))
      my.tap()
      let code = app.buttons["我的用户码"]
      XCTAssertTrue(code.waitForExistence(timeout: 10), "我的页头未出现")
      // 背景入口没有独立语义节点；以实际用户码按钮定位同一页头的中部背景，避开右侧按钮和下方资料卡。 / There is no independent semantic node at the background entrance; use the actual user code button to locate the middle background of the same page header, avoiding the right button and the lower data card.
      let background = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        .withOffset(CGVector(dx: 0, dy: code.frame.midY + 24))
      background.tap()
      let opened = category("公文").waitForExistence(timeout: 5)
      NSLog("OWN_PROFILE_UI stage=open category=%d my_header=%d local_identity_missing=%d read_failed=%d", opened ? 1 : 0,
        code.exists ? 1 : 0,
        app.staticTexts["本地尚未保存公民号，请主动刷新身份"].exists ? 1 : 0,
        app.staticTexts["本地用户资料读取失败，请重试"].exists ? 1 : 0)
      XCTAssertTrue(opened, "背景未打开本人主页或分类语义节点未出现")
      XCTAssertFalse(app.staticTexts["暂时无法验证身份，请稍后重试"].exists)
    }
    for iteration in 0..<2 {
      app.launch()
      try openProfile()
      for label in ["竞选", "视频", "文章", "公文"] {
        let tab = category(label)
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "缺少主页分类")
        tab.tap()
        XCTAssertFalse(app.staticTexts["暂时无法验证身份，请稍后重试"].exists)
        if label == "视频" {
          XCTAssertFalse(app.staticTexts["还没有视频"].exists,
            "本人本地视频空态不能推断远端不存在")
          NSLog("OWN_PROFILE_UI stage=video local_empty=%d",
            app.staticTexts["本地尚未保存此类内容，下拉刷新"].exists ? 1 : 0)
        }
      }
      // 主页显式使用无tooltip的SliverAppBar leading图标；读取实际可点按钮边框定位左上角。 / The homepage explicitly uses the SliverAppBar leading icon without tooltip; read the actual clickable button border to locate the upper left corner.
      // 不假定它有“返回”文字，也不使用个人昵称或正文作为定位条件。 / It is not assumed that it has a "return" text, nor does it use a personal nickname or body as a positioning condition.
      let leadingButtons = app.buttons.allElementsBoundByIndex.filter {
        $0.isHittable && $0.frame.width > 0 && $0.frame.minX < app.frame.width * 0.15
          && $0.frame.maxY < app.frame.height * 0.20
      }.sorted { $0.frame.minY < $1.frame.minY }
      let back = try XCTUnwrap(leadingButtons.first, "主页左上角返回按钮未出现")
      back.tap()
      XCTAssertTrue(app.buttons["我的用户码"].waitForExistence(timeout: 5))
      NSLog("OWN_PROFILE_UI stage=navigation iteration=%d passed=1", iteration)
      app.terminate()
    }
  }

  /// 空钱包使用App自己的创建页；模拟器缺少硬件保护时必须禁用热钱包操作。 / The empty wallet uses the App's own creation page; when the simulator lacks hardware protection, the hot wallet operation must be disabled.
  /// 只检查公开选项、冷导入空输入失败及返回，不填写密码或助记词。 / Only check the public option, cold import empty input failure and return, do not fill in the password or mnemonic phrase.
  func testWalletGateShowsOnboardingAndColdImportWithoutSecretInput() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)

    let create = walletGateCreate(in: app)
    guard create.waitForExistence(timeout: 10) else {
      throw XCTSkip("已有账户不能重新制造空钱包条件；空钱包回归应在冷账户导入前执行")
    }
    let importing = app.buttons["已有钱包？导入助记词"]
    XCTAssertTrue(importing.exists, "空钱包门禁缺少助记词导入入口")

    for count in [12, 18, 24] {
      let option = app.descendants(matching: .any).matching(
        NSPredicate(format: "label BEGINSWITH %@", "\(count) 个助记词")).firstMatch
      XCTAssertTrue(option.waitForExistence(timeout: 10), "缺少助记词数量选项")
    }
    #if targetEnvironment(simulator)
    // 提示卡会合并标题与说明为同一个Flutter语义标签，按完整标题包含关系定位。 / The prompt card will combine the title and description into the same Flutter semantic label, and locate the relationship according to the full title.
    let warning = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "未检测到系统锁屏")).firstMatch
    XCTAssertTrue(warning.waitForExistence(timeout: 10), "模拟器必须显示硬件保护不足")
    XCTAssertFalse(create.isEnabled, "缺少硬件保护不得创建热钱包")
    XCTAssertFalse(importing.isEnabled, "缺少硬件保护不得导入热钱包")
    #endif
    let cold = app.buttons["导入冷钱包"]
    for _ in 0..<3 where !cold.isHittable { app.swipeUp() }
    XCTAssertTrue(cold.isHittable && cold.isEnabled)
    cold.tap()
    let confirm = app.buttons["确认导入"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    confirm.tap()
    XCTAssertTrue(confirm.waitForExistence(timeout: 5), "空地址必须保留导入页")
    XCTAssertFalse(chatTab(in: app).exists, "空地址不得进入主导航")
    let back = app.buttons.allElementsBoundByIndex.filter {
      $0.isHittable && $0.frame.minX < app.frame.width * 0.15
        && $0.frame.maxY < app.frame.height * 0.20
    }.sorted { $0.frame.minY < $1.frame.minY }
    try XCTUnwrap(back.first, "冷导入页缺少返回按钮").tap()
    XCTAssertTrue(create.waitForExistence(timeout: 10))
  }

  /// 只在模拟器导入公开开发账户Bob的地址；没有私钥、密码或签名操作。 / Only import the address of the public development account Bob in the simulator; there is no private key, password or signature operation.
  /// 正常入口保存冷账户后应能切换五个主导航，终止重启也不得回到钱包初始化。 / After saving the cold account at the normal entrance, you should be able to switch five main navigations, and you should not return to the wallet initialization when you terminate the restart.
  func testSimulatorPublicColdUserNavigationAndRelaunch() throws {
    #if targetEnvironment(simulator)
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    func finishFirstWalletIntroduction() throws {
      // 正常初始化会先引导身份页并请求通知；拒绝通知，返回原有五主导航，不做身份授权。 / Normal initialization will first guide the identity page and request notification; reject the notification, return to the original five main navigation, and do not do identity authorization.
      let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let notification = springboard.alerts.matching(NSPredicate(format:
        "label CONTAINS %@ OR label CONTAINS %@", "通知", "Notifications")).firstMatch
      if notification.waitForExistence(timeout: 5) {
        let deny = notification.buttons.matching(NSPredicate(format:
          "label IN %@", ["不允许", "Don't Allow"])).firstMatch
        XCTAssertTrue(deny.exists, "通知提示缺少拒绝按钮")
        deny.tap()
      }
      if !chatTab(in: app).exists {
        let visitor = app.descendants(matching: .any).matching(NSPredicate(format:
          "label CONTAINS %@", "身份·访客")).firstMatch
        XCTAssertTrue(visitor.waitForExistence(timeout: 10), "初次冷账户引导未进入身份页")
        let back = app.buttons.allElementsBoundByIndex.filter {
          $0.isHittable && $0.frame.minX < app.frame.width * 0.15
            && $0.frame.maxY < app.frame.height * 0.20
        }.sorted { $0.frame.minY < $1.frame.minY }
        try XCTUnwrap(back.first, "身份引导页缺少返回按钮").tap()
      }
    }
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    if walletGateCreate(in: app).waitForExistence(timeout: 5) {
      let cold = app.buttons["导入冷钱包"]
      for _ in 0..<3 where !cold.isHittable { app.swipeUp() }
      XCTAssertTrue(cold.isHittable && cold.isEnabled)
      cold.tap()
      let predicate = NSPredicate(format: "label CONTAINS %@", "请输入 AccountId 或公民链 CC58 地址")
      let multiline = app.textViews.matching(predicate).firstMatch
      let singleline = app.textFields.matching(predicate).firstMatch
      let field = multiline.waitForExistence(timeout: 3) ? multiline : singleline
      XCTAssertTrue(field.waitForExistence(timeout: 10), "冷地址输入框未出现")
      field.tap()
      // 使用 Bob 的公民链公开测试地址。 / Use Bob's CitizenChain public test address.
      field.typeText("w5EotDL8TadNBLbBaiiB1jfQnaxqvXYQFosgUgUSWRPgi2eNy")
      app.buttons["确认导入"].tap()
    }
    try finishFirstWalletIntroduction()
    for _ in 0..<2 {
      XCTAssertTrue(chatTab(in: app).waitForExistence(timeout: 30), "公开冷账户没有进入主导航")
      XCTAssertFalse(walletGateCreate(in: app).exists)
      for label in ["广场", "公民", "聊天", "交易", "我的"] {
        // 主导航含系统Tab语义，避免把“我的通讯录”等页面按钮当作“我的”标签。 / The main navigation contains system Tab semantics, avoiding using page buttons such as "My Address Book" as "My" label.
        let tab = app.buttons.matching(NSPredicate(format:
          "label BEGINSWITH %@ AND label CONTAINS %@", label, "Tab ")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10) && tab.isHittable, "缺少主导航：\(label)")
        tab.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(chatTab(in: app).exists, "切页后主导航消失")
      }
      app.terminate()
      app.launch()
      dismissPermissionGuideIfNeeded(in: app)
      try finishFirstWalletIntroduction()
    }
    XCTAssertTrue(chatTab(in: app).waitForExistence(timeout: 20))
    #else
    throw XCTSkip("公开冷账户自动导入仅允许在模拟器执行")
    #endif
  }

  /// 仅在模拟器以获准公开地址替换本轮唯一指定开发冷账户，不读取或导入签名材料。 / Only replace the unique designated development cold account of this round with the approved public address in the simulator, and do not read or import signature materials.
  func testSimulatorPrepareRegisteredPublicColdAccount() throws {
    #if targetEnvironment(simulator)
    let address = try XCTUnwrap(ProcessInfo.processInfo.environment["CITIZENAPP_PUBLIC_TEST_ADDRESS"])
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    if !walletGateCreate(in: app).exists {
    try requireMainNavigation(in: app)
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "我的", "Tab ")).firstMatch.tap()
    let wallet = app.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS %@ AND label CONTAINS %@", "钱包", "管理账户")).firstMatch
    XCTAssertTrue(wallet.waitForExistence(timeout: 10))
    wallet.tap()
    let rows = app.descendants(matching: .any).matching(identifier: "wallet-cold-row")
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(rows.count, 1, "准备测试只允许处理本轮唯一开发冷账户")
    guard rows.count == 1 else { return }
    rows.firstMatch.tap()
    // 地址实际按屏幕宽度分为两行；按语义显示顺序拼接公开地址后再做完整比较。 / The address is actually divided into two lines according to the width of the screen; splice the public address according to the semantic display order before making a complete comparison.
    let labels = app.descendants(matching: .any).allElementsBoundByIndex.map {
      $0.label.components(separatedBy: .whitespacesAndNewlines).joined()
    }
    if labels.contains(where: { $0.contains(address) }) { return }
    // 替换只允许本轮明确指定的旧公开测试账户；不读取私钥，不清理未知账户。 / Replace only the old public test account clearly designated in this round; do not read the private key and do not clean up the unknown account.
    let previousAddress = ProcessInfo.processInfo.environment["CITIZENAPP_PREVIOUS_PUBLIC_TEST_ADDRESS"]
      ?? "w5EotDL8TadNBLbBaiiB1jfQnaxqvXYQFosgUgUSWRPgi2eNy"
    guard labels.contains(where: { $0.contains(previousAddress) }) else {
      XCTFail("不得清理非本轮指定的公开测试账户")
      return
    }
    let back = app.buttons.allElementsBoundByIndex.filter {
      $0.isHittable && $0.frame.minX < app.frame.width * 0.15 && $0.frame.maxY < app.frame.height * 0.20
    }.sorted { $0.frame.minY < $1.frame.minY }
    try XCTUnwrap(back.first).tap()
    // 返回后重新定位系统菜单按钮，避免不同设备尺寸及返回动画使旧坐标失效。 / After returning, reposition the system menu button to avoid different device sizes and return animations that invalidate the old coordinates.
    guard rows.firstMatch.waitForExistence(timeout: 10) else {
      XCTFail("返回后没有找到本轮唯一冷账户")
      return
    }
    let menu = app.buttons["Show menu"].firstMatch
    guard menu.waitForExistence(timeout: 10) else {
      XCTFail("没有找到冷账户菜单")
      return
    }
    menu.tap()
    let deleteWallet = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "删除钱包")).firstMatch
    guard deleteWallet.waitForExistence(timeout: 5) else {
      XCTFail("冷账户菜单未打开，不执行删除")
      return
    }
    deleteWallet.tap()
    let delete = app.buttons["删除"]
    XCTAssertTrue(delete.waitForExistence(timeout: 5))
    delete.tap()
    }
    let cold = app.buttons["导入冷钱包"]
    for _ in 0..<3 where !cold.isHittable { app.swipeUp() }
    XCTAssertTrue(cold.waitForExistence(timeout: 10))
    cold.tap()
    let predicate = NSPredicate(format: "label CONTAINS %@", "请输入 AccountId 或公民链 CC58 地址")
    let multiline = app.textViews.matching(predicate).firstMatch
    let field = multiline.waitForExistence(timeout: 3) ? multiline : app.textFields.matching(predicate).firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(address)
    app.buttons["确认导入"].tap()
    // 已注册地址可能触发持钥证明；这里只验证边界并取消，不能伪造已完成身份认证。 / The registered address may trigger the proof of ownership; here only the boundary is verified and canceled, and the completed identity authentication cannot be forged.
    let cancel = app.buttons["取消"]
    if cancel.waitForExistence(timeout: 10) { cancel.tap() }
    if !chatTab(in: app).exists {
      let identity = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "身份·访客")).firstMatch
      XCTAssertTrue(identity.waitForExistence(timeout: 10), "取消持钥验证后应保留身份页")
      let back = app.buttons.allElementsBoundByIndex.filter {
        $0.frame.width > 0 && $0.frame.minX < app.frame.width * 0.15
          && $0.frame.maxY < app.frame.height * 0.20 && $0.isHittable
      }.sorted { $0.frame.minY < $1.frame.minY }
      try XCTUnwrap(back.first).tap()
    }
    XCTAssertTrue(chatTab(in: app).waitForExistence(timeout: 30), "冷账户导入后应返回主导航")
    // 成功提示不能代替持久化验收：重启后打开唯一冷账户并核对完整公开地址。 / The successful prompt cannot replace the persistent acceptance: after restarting, open the only cold account and check the complete public address.
    app.terminate()
    app.launch()
    try requireMainNavigation(in: app)
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "我的", "Tab ")).firstMatch.tap()
    let restoredWallet = app.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS %@ AND label CONTAINS %@", "钱包", "管理账户")).firstMatch
    XCTAssertTrue(restoredWallet.waitForExistence(timeout: 10))
    restoredWallet.tap()
    let restoredRows = app.descendants(matching: .any).matching(identifier: "wallet-cold-row")
    XCTAssertTrue(restoredRows.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(restoredRows.count, 1)
    restoredRows.firstMatch.tap()
    let restoredLabels = app.descendants(matching: .any).allElementsBoundByIndex.map {
      $0.label.components(separatedBy: .whitespacesAndNewlines).joined()
    }
    XCTAssertTrue(restoredLabels.contains(where: { $0.contains(address) }),
      "重启后的冷账户必须与指定公开地址完整一致")
    #else
    throw XCTSkip("公开测试账户准备仅允许模拟器执行")
    #endif
  }

  func testInstalledReleaseLaunchesAndExposesMainNavigation() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    XCTAssertTrue(
      app.wait(for: .runningForeground, timeout: 20),
      "设备中已安装的 Release CitizenApp 未进入前台"
    )
    XCTAssertTrue(
      chatTab(in: app).waitForExistence(timeout: 20),
      "CitizenApp 未进入包含五个主导航入口的已登录界面"
    )
    attachScreenshot(app, name: "CitizenApp-主界面")
  }

  /// 使用既有账户，只读进入我的页；不导入、删除账户或代签首次设备登记。 / Use the existing account to inspect the My page without modifying data; do not import or delete accounts, or sign the first device registration.
  private func openExistingAccountServices() throws -> XCUIApplication {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    let my = app.buttons.matching(NSPredicate(format:
      "label BEGINSWITH %@ AND label CONTAINS %@", "我的", "Tab ")).firstMatch
    XCTAssertTrue(my.waitForExistence(timeout: 10))
    my.tap()
    XCTAssertTrue(app.buttons["我的用户码"].waitForExistence(timeout: 10),
      "未进入实际我的页，禁止继续寻找账户入口")
    return app
  }

  /// 闭集场景只触发读取；HTTP是否完成、状态及耗时由同轮CitizenHttp核对。 / The closed set scene only triggers reading; whether HTTP is completed, status and time consumption are checked by CitizenHttp in the same round.
  /// 不打印元素树、账户内容或截图；不点击通知项、全部已读或任何交易动作。 / Do not print element trees, account contents or screenshots; do not click on notification items, read all or any transaction actions.
  private func serviceReadScene() throws -> String {
    let scene = ProcessInfo.processInfo.environment["CITIZEN_READONLY_SCENE"] ?? ""
    guard ["recommended", "following", "campaign", "article", "videos",
      "creator", "profile", "notifications"].contains(scene) else {
      throw XCTSkip("须在测试运行器指定闭集只读场景")
    }
    return scene
  }

  func testServiceReadOnlyAction() throws {
    let scene = try serviceReadScene()
    let app = try openExistingAccountServices()
    if scene == "creator" {
      let entry = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "创作者")).firstMatch
      XCTAssertTrue(entry.waitForExistence(timeout: 10))
      entry.tap()
      let refresh = app.buttons["刷新"]
      XCTAssertTrue(refresh.waitForExistence(timeout: 10))
      refresh.tap()
    } else if scene == "profile" {
      let code = app.buttons["我的用户码"]
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        .withOffset(CGVector(dx: 0, dy: code.frame.midY + 24)).tap()
      XCTAssertTrue(app.staticTexts["公文"].waitForExistence(timeout: 10))
      app.swipeDown()
    } else {
      let square = app.buttons.matching(NSPredicate(format:
        "label BEGINSWITH %@ AND label CONTAINS %@", "广场", "Tab ")).firstMatch
      XCTAssertTrue(square.waitForExistence(timeout: 10))
      square.tap()
      if scene == "notifications" {
        let notifications = app.buttons["通知"]
        XCTAssertTrue(notifications.waitForExistence(timeout: 10))
        notifications.tap()
      } else {
        let labels = ["recommended": "推荐", "following": "关注", "campaign": "竞选",
          "article": "文章", "videos": "视频"]
        let category = app.staticTexts[try XCTUnwrap(labels[scene])].firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        category.tap()
        // 当前分类可能已选中，仍下拉显式发起本轮读取，不以缓存首帧充当成功。 / The current classification may have been selected, and the pull-down still explicitly initiates this round of reading, and does not act as a success with the first frame of the cache.
        app.swipeDown()
      }
    }
    NSLog("SERVICE_UI scene=%@ action=1", scene)
  }

  /// 调度方先取得当轮对应HTTP终态，再执行结果检查；本方法不重启App。 / The dispatcher first obtains the corresponding HTTP terminal state of the current round, and then performs the result check; this method does not restart the App.
  /// 页面通过只代表UI检查通过，必须联合HTTP业务结果才能认定连接正常。 / The page only represents the UI check, and the HTTP business results must be combined to determine that the connection is normal.
  func testServiceReadOnlyResult() throws {
    let scene = try serviceReadScene()
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    if scene == "notifications" {
      XCTAssertTrue(app.buttons["全部已读"].waitForExistence(timeout: 10),
        "真实通知列表没有打开")
    } else if scene == "creator" {
      XCTAssertTrue(app.staticTexts["创作者"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["刷新"].isEnabled)
    } else if scene == "profile" {
      XCTAssertTrue(app.staticTexts["公文"].waitForExistence(timeout: 10))
      XCTAssertFalse(app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "正在刷新内容")).firstMatch.exists)
    } else {
      let labels = ["recommended": "推荐", "following": "关注", "campaign": "竞选",
        "article": "文章", "videos": "视频"]
      XCTAssertTrue(app.staticTexts[try XCTUnwrap(labels[scene])].firstMatch.exists)
    }
    let failure = app.staticTexts.matching(NSPredicate(format:
      "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
      "失败", "暂时不可用", "准备未完成", "身份同步中", "无法核实")).firstMatch
    XCTAssertFalse(failure.exists, "页面仍有服务或身份失败提示")
    NSLog("SERVICE_UI scene=%@ surface=1", scene)
  }

  /// 只读打开原钱包页；入口不依赖可能变化的副标题，不进入添加或导入流程。 / Open the existing wallet page for read-only inspection; locate its entry without relying on a changeable subtitle, and do not enter add or import flows.
  private func openExistingWallet() throws -> XCUIApplication {
    let app = try openExistingAccountServices()
    let wallet = app.descendants(matching: .any).matching(NSPredicate(
      format: "label MATCHES %@", "(?s)^钱包(?:\\s.*)?$")).firstMatch
    XCTAssertTrue(wallet.waitForExistence(timeout: 10), "我的页缺少钱包入口")
    wallet.tap()
    XCTAssertTrue(app.staticTexts["我的钱包"].waitForExistence(timeout: 10))
    return app
  }

  /// 热账户用原序号徽标定位；WalletAccountTile没有wallet-hot-row标识。 / The hot account is positioned with the original serial number logo; WalletAccountTile does not have wallet-hot-row logo.
  /// 语义仅在内存取公开序号，其他行内容不输出或保存，不增加生产语义。 / Semantics only takes the public serial number in memory, and other line contents are not output or saved, and production semantics are not added.
  private func hotAccountBadges(in app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(NSPredicate(
      format: "label MATCHES %@", "(?s)^#[0-9]+(?:\\s.*)?$"))
  }

  private func observedHotAccountIndices(in app: XCUIApplication) -> Set<Int> {
    var indices = Set<Int>()
    for attempt in 0...12 {
      for badge in hotAccountBadges(in: app).allElementsBoundByIndex
        where badge.isHittable {
        let prefix = badge.label.prefix { !$0.isWhitespace }
        if let index = Int(prefix.dropFirst()) { indices.insert(index) }
      }
      if attempt < 12 { app.swipeUp() }
    }
    return indices
  }

  /// 真实通讯录验收必须收到云端同步结果；显示本地记录或失败横幅不能判为成功。 / The real address book acceptance must receive the cloud synchronization results; displaying local records or failed banners cannot be judged as successful.
  func testRegisteredContactsCloudSyncSucceeds() throws {
    let app = try openExistingAccountServices()
    let contacts = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "通讯录")).firstMatch
    XCTAssertTrue(contacts.waitForExistence(timeout: 10))
    contacts.tap()
    XCTAssertTrue(app.staticTexts["我的通讯录"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["云端已同步"].waitForExistence(timeout: 60),
      "通讯录没有完成真实云端同步；设备登记缺失时应保留失败结果")
    XCTAssertFalse(app.staticTexts["同步失败，点击重试"].exists)
    XCTAssertFalse(app.staticTexts["离线，显示本地通讯录"].exists)
  }

  /// 会员必须完成当轮刷新并出现已就绪业务动作；静态卡片不能代替动态数据成功。 / Members must complete the current round of refresh and have ready business actions; static cards cannot replace dynamic data successfully.
  /// 只观察按钮状态，禁止点击订阅、更换或取消等交易动作，不附加账户截图。 / Only observe the status of the button. It is forbidden to click on transaction actions such as subscription, replacement or cancellation, and do not attach account screenshots.
  func testRegisteredMembershipRefreshSucceeds() throws {
    let app = try openExistingAccountServices()
    let membership = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "会员｜订阅")).firstMatch
    XCTAssertTrue(membership.waitForExistence(timeout: 10))
    membership.tap()
    let refresh = app.buttons["刷新"]
    XCTAssertTrue(refresh.waitForExistence(timeout: 10))
    let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: refresh)
    XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 60), .completed,
      "会员首次动态读取未结束")
    refresh.tap()
    let action = app.descendants(matching: .any).matching(NSPredicate(format:
      "label IN %@ AND enabled == true", ["订阅", "更换为此档", "取消订阅"])).firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 60), "会员动态数据或链上价格尚未就绪")
    XCTAssertTrue(action.isHittable, "会员业务动作尚不可用")
    let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: refresh)
    XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 60), .completed)
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:
      "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
      "失败", "暂时不可用", "授权尚未完成")).firstMatch.exists)
  }

  /// 三类关注关系均须完成真实读取；认证提示、首帧加载和错误空态均不得算成功。 / All three types of attention relationships must complete the real reading; authentication prompts, first frame loading and error blanks cannot be counted as successful.
  func testRegisteredThreeFollowListsSucceed() throws {
    let app = try openExistingAccountServices()
    let code = app.buttons["我的用户码"]
    XCTAssertTrue(code.waitForExistence(timeout: 10))
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
      .withOffset(CGVector(dx: 0, dy: code.frame.midY + 24)).tap()
    for (label, empty) in [("关注", "还没有关注任何人"), ("关注者", "还没有关注者"), ("互关", "还没有互关用户")] {
      let stat = app.descendants(matching: .any).matching(NSPredicate(format:
        "label MATCHES %@", "[0-9]+ +" + label)).firstMatch
      XCTAssertTrue(stat.waitForExistence(timeout: 10), "本人主页缺少关注关系入口")
      stat.tap()
      XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 60), "关注关系页未实际打开")
      let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        app.staticTexts[empty].exists || app.descendants(matching: .any).matching(
          NSPredicate(format: "label MATCHES %@", "(?s).*CN[0-9]{3}-CTZN[0-9]-[0-9]{9}-[0-9]{4}.*")).firstMatch.isHittable
      }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 30), .completed,
        "关注关系没有成功空态或真实列表")
      XCTAssertFalse(app.staticTexts["加载失败，请返回重试"].exists)
      let back = app.buttons.allElementsBoundByIndex.filter {
        $0.isHittable && $0.frame.width > 0 && $0.frame.minX < app.frame.width * 0.15
          && $0.frame.maxY < app.frame.height * 0.20
      }.sorted { $0.frame.minY < $1.frame.minY }
      try XCTUnwrap(back.first).tap()
    }
  }

  /// 长期回归门禁：聊天页必须在 30 秒内离开首帧加载状态。 / Long-term regression testing access control: The chat page must leave the first frame loading state within 30 seconds.
  ///
  /// 本用例只验证首帧加载上界，禁止用无限转圈掩盖原生回调不返回。 / This use case only verifies the first frame loading upper limit, and it is forbidden to cover up the native callback with infinite circles.
  func testChatLeavesInitialLoadingWithinThirtySeconds() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let chatTab = chatTab(in: app)
    XCTAssertTrue(chatTab.waitForExistence(timeout: 20), "找不到聊天主导航入口")
    chatTab.tap()

    let chatTitle = app.staticTexts["聊天"].firstMatch
    XCTAssertTrue(chatTitle.waitForExistence(timeout: 10), "聊天页没有完成导航")

    let loading = app.staticTexts["正在读取本地会话"]
    if loading.exists {
      let finished = expectation(
        for: NSPredicate(format: "exists == false"),
        evaluatedWith: loading
      )
      let result = XCTWaiter.wait(for: [finished], timeout: 30)
      XCTAssertEqual(result, .completed, "聊天页超过 30 秒仍停在本地会话加载状态")
    }
    XCTAssertFalse(app.staticTexts["聊天暂时无法使用，请稍后重试"].exists,
        "已有身份的正式包必须实际打开聊天，不能以加载消失当作成功")
    XCTAssertFalse(app.buttons["验证并准备聊天与通讯录密钥"].exists,
        "聊天页面不得增加用途钥准备按钮")

  }

  /// 双真机验收的身份读取只取页面公开公民号，不访问钱包、数据库或密钥。 / The identity reading of the double real machine acceptance only takes the page public citizen number, and does not access the wallet, database or key.
  func testChatE2EReadIdentity() throws {
    let app = try chatE2ELaunch()
    let myTab = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "我的")).firstMatch
    XCTAssertTrue(myTab.waitForExistence(timeout: 20), "找不到我的主导航入口")
    myTab.tap()
    let identity = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "注册与查看")).firstMatch
    XCTAssertTrue(identity.waitForExistence(timeout: 15), "我的页面没有身份入口")
    identity.tap()
    let cidPattern = "CN[0-9]{3}-CTZN[0-9]-[0-9]{9}-[0-9]{4}"
    let candidates = Set(app.descendants(matching: .any).allElementsBoundByIndex.compactMap { element in
      element.label.range(of: cidPattern, options: .regularExpression).map { String(element.label[$0]) }
    })
    XCTAssertEqual(candidates.count, 1, "无法唯一读取本机公民号")
    if let cid = candidates.first { NSLog("CHAT_E2E_IPHONE_CID=%@", cid) }
  }

  /// 只向预先匹配公民号的联系人发送本轮唯一文字和 emoji。 / Only send the unique text and emoji of this round to the contacts who pre-match the citizen number.
  func testChatE2ESend() throws {
    let app = try chatE2ELaunch()
    let peer = try chatE2EParameter("CHAT_E2E_PEER_CID", pattern: "^CN[0-9]{3}-CTZN[0-9]-[0-9]{9}-[0-9]{4}$")
    let marker = try chatE2EParameter("CHAT_E2E_MARKER", pattern: "^CITIZEN_E2E_[0-9]{10}_[0-9]{6}$")
    try chatE2EOpenPeer(in: app, cid: peer)
    try chatE2ESendText(in: app, text: marker)
    try chatE2ESendText(in: app, text: "\u{1F600}" + marker)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.waitForExistence(timeout: 20), "发送后没有本地消息")
    NSLog("CHAT_E2E_IPHONE_SENT=1")
  }

  /// Pixel 回复后完全终止并重启 App；每条本轮消息只能显示一次且可继续发送。 / Pixel completely terminates and restarts the App after replying; each message in this round can only be displayed once and can continue to be sent.
  func testChatE2EVerifyRestart() throws {
    let app = try chatE2ELaunch()
    let peer = try chatE2EParameter("CHAT_E2E_PEER_CID", pattern: "^CN[0-9]{3}-CTZN[0-9]-[0-9]{9}-[0-9]{4}$")
    let marker = try chatE2EParameter("CHAT_E2E_MARKER", pattern: "^CITIZEN_E2E_[0-9]{10}_[0-9]{6}$")
    try chatE2EOpenPeer(in: app, cid: peer)
    let reply = "PIXEL_" + marker
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", reply)).firstMatch.waitForExistence(timeout: 60), "没有收到 Pixel 文字回复")
    app.terminate()
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "重启失败")
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    try chatE2EOpenPeer(in: app, cid: peer)
    XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", marker)).count, 1, "重启后原文字重复或消失")
    XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "\u{1F600}" + marker)).count, 1, "重启后 emoji 重复或消失")
    XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", reply)).count, 1, "重启后 Pixel 回复重复或消失")
    try chatE2ESendText(in: app, text: "AFTER_RESTART_" + marker)
    NSLog("CHAT_E2E_IPHONE_RESTART_VERIFIED=1")
  }

  private func chatE2ELaunch() throws -> XCUIApplication {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "公民 App 未启动")
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    return app
  }

  private func chatE2EParameter(_ name: String, pattern: String) throws -> String {
    guard let value = ProcessInfo.processInfo.environment[name],
          value.range(of: pattern, options: .regularExpression) != nil else {
      throw NSError(domain: "CitizenChatE2E", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "双机测试参数缺失或无效：\(name)"])
    }
    return value
  }

  private func chatE2EOpenPeer(in app: XCUIApplication, cid: String) throws {
    let chat = chatTab(in: app)
    XCTAssertTrue(chat.waitForExistence(timeout: 20), "没有聊天入口")
    chat.tap()
    let add = app.buttons.matching(NSPredicate(format: "label == %@", "新建")).firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 15), "没有聊天新建入口")
    add.tap()
    let direct = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "发私信")).firstMatch
    XCTAssertTrue(direct.waitForExistence(timeout: 10), "没有发私信入口")
    direct.tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "选择联系人")).firstMatch.waitForExistence(timeout: 20), "没有进入联系人单选页")
    let target = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "公民号：" + cid)).firstMatch
    XCTAssertTrue(target.waitForExistence(timeout: 20), "预期对端不在本机通讯录，拒绝向其它联系人发送")
    XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "公民号：" + cid)).count, 1, "目标联系人不唯一")
    target.tap()
    XCTAssertTrue(app.textFields.matching(NSPredicate(format: "label == %@ OR identifier == %@", "输入消息", "chat-text-input")).firstMatch.waitForExistence(timeout: 20), "没有进入私聊输入页")
  }

  private func chatE2ESendText(in app: XCUIApplication, text: String) throws {
    let field = app.textFields.matching(NSPredicate(format: "label == %@ OR identifier == %@", "输入消息", "chat-text-input")).firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), "聊天输入框不存在")
    field.tap()
    field.typeText(text)
    let send = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["send", "Send", "发送"])).firstMatch
    XCTAssertTrue(send.waitForExistence(timeout: 10), "聊天键盘没有发送键")
    send.tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch.waitForExistence(timeout: 20), "文字发送后没有出现在会话")
  }

  /// 广场发布文章黑盒验收：菜单必须进入新版文章编辑器，并只暴露统一媒体入口。 / Black box acceptance of the square release article: the menu must enter the new version of the article editor, and only expose the unified media entrance.
  func testArticleComposerExposesUnifiedMediaEntry() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    // 每次重启均明确导航，不能依赖上次选中的Tab或首屏默认值。 / Each restart is clearly navigated, and cannot rely on the last selected Tab or the default value of the first screen.
    let square = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "广场")).firstMatch
    XCTAssertTrue(square.waitForExistence(timeout: 10), "找不到广场主导航入口")
    square.tap()
    XCTAssertFalse(app.staticTexts["初始化本机聊天设备"].exists)

    let publish = app.buttons.matching(
      NSPredicate(format: "label == %@", "发布")
    ).firstMatch
    XCTAssertTrue(publish.waitForExistence(timeout: 20), "广场缺少发布按钮")
    publish.tap()

    let publishArticle = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "发布文章")
    ).firstMatch
    XCTAssertTrue(publishArticle.waitForExistence(timeout: 10), "发布圆弧缺少文章入口")
    publishArticle.tap()

    XCTAssertTrue(app.staticTexts["发文章"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["0/50"].waitForExistence(timeout: 10))
    XCTAssertTrue(
      app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH %@", "正文 ")
      ).firstMatch.exists
    )
    XCTAssertTrue(
      app.buttons["插入图片或视频"].exists,
      "文章编辑器没有统一图片/视频入口"
    )
    XCTAssertFalse(app.buttons["插入视频"].exists, "旧独立视频入口仍有残留")

    let addSection = app.buttons["添加图文框"]
    let cover = app.buttons["选择首图"]
    let inlineMedia = app.buttons["插入图片或视频"]
    XCTAssertTrue(addSection.exists)
    XCTAssertTrue(cover.exists)
    XCTAssertEqual(cover.frame.maxX, addSection.frame.maxX, accuracy: 1.5)
    XCTAssertEqual(inlineMedia.frame.maxX, addSection.frame.maxX, accuracy: 1.5)
  }

  /// iOS 必须直接显示安装包内的完整版本，不能依赖 Android APK 更新接口。 / iOS must directly display the full version in the installation package and cannot rely on the Android APK update interface.
  func testAboutDisplaysCompleteInstalledVersion() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let myTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "我的")
    ).firstMatch
    XCTAssertTrue(myTab.waitForExistence(timeout: 20), "找不到我的主导航入口")
    myTab.tap()

    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "设置")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10), "我的页缺少设置入口")
    settings.tap()
    XCTAssertTrue(app.staticTexts["关于"].waitForExistence(timeout: 10))

    let version = app.descendants(matching: .any).matching(
      NSPredicate(format: "label MATCHES %@", ".*v[0-9]+\\.[0-9]+\\.[0-9]+.*")
    ).firstMatch
    attachScreenshot(app, name: "CitizenApp-iOS完整版本")
    XCTAssertTrue(version.waitForExistence(timeout: 10), "iOS 关于页未显示完整本机版本")
    XCTAssertFalse(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", "v...")
      ).firstMatch.exists,
      "iOS 关于页仍显示旧占位版本"
    )
  }

  /// 治理顶部只保留白皮书与国家储委会等高双列，不再显示重复分组标题。 / At the top of the governance, only the white paper and the National Reserve Committee and other high double columns are kept, and repeated grouping titles will no longer be displayed.
  func testGovernanceTopCardsAreParallelAndEqualHeight() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let citizenTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "公民")
    ).firstMatch
    XCTAssertTrue(citizenTab.waitForExistence(timeout: 20), "找不到公民主导航入口")
    citizenTab.tap()

    let governance = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "治理")
    ).firstMatch
    XCTAssertTrue(governance.waitForExistence(timeout: 10), "公民页缺少治理子 Tab")
    governance.tap()

    let whitepaper = app.staticTexts["《公民链白皮书》"]
    let nationalCouncil = app.staticTexts["国家储委会"]
    XCTAssertTrue(whitepaper.waitForExistence(timeout: 10))
    XCTAssertTrue(nationalCouncil.waitForExistence(timeout: 10))
    XCTAssertEqual(whitepaper.frame.midY, nationalCouncil.frame.midY, accuracy: 3)
    XCTAssertFalse(app.staticTexts["治理机构"].exists, "治理页仍显示重复标题")
  }

  /// 交易Tab必须继续显示原有公民链顶栏，并从真实CitizenSDK链状态得到非递减finalized高度。 / The transaction Tab must continue to display the original CitizenChain top bar and obtain the non-decremental finalized height from the real CitizenSDK chain status.
  /// 本用例只截取不含输入值的空交易表单，绝不填写账户、金额、备注或签名内容。 / This use case only intercepts empty trading forms without input values, and never fills in the account, amount, notes or signature content.
  func testTransactionTabPreservesLiveChainHeaderAndEmptyPaymentForm() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let transactionTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "交易")
    ).firstMatch
    XCTAssertTrue(transactionTab.waitForExistence(timeout: 20), "找不到交易主导航入口")
    transactionTab.tap()

    let chainStatus = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "公民链", "最终区块")
    ).firstMatch
    XCTAssertTrue(chainStatus.waitForExistence(timeout: 20), "交易Tab缺少原有公民链状态顶栏")
    let finalized = expectation(
      for: NSPredicate(format: "label MATCHES %@", ".*最终区块 [0-9]+.*"),
      evaluatedWith: chainStatus
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [finalized], timeout: 120),
      .completed,
      "CitizenSDK轻节点在120秒内没有提供真实finalized高度"
    )
    let firstHeight = try XCTUnwrap(finalizedHeight(from: chainStatus.label))
    Thread.sleep(forTimeInterval: 7)
    let secondHeight = try XCTUnwrap(finalizedHeight(from: chainStatus.label))
    XCTAssertGreaterThanOrEqual(secondHeight, firstHeight, "finalized高度发生回退")

    for label in ["请输入账户", "请输入金额", "请输入转账备注（选填）"] {
      XCTAssertTrue(
        app.descendants(matching: .any).matching(
          NSPredicate(format: "label == %@", label)
        ).firstMatch.waitForExistence(timeout: 10),
        "交易Tab缺少原有空表单字段：\(label)"
      )
    }
    XCTAssertTrue(app.buttons["选择交易钱包"].exists, "交易Tab缺少原有钱包选择入口")
  }

  /// 只读实网观察：只提取公开最终块高度及连接标志，不读取表单、不截图、不发交易。 / Read-only real network observation: only extract the public final block height and connection logo, do not read the form, do not take screenshots, and do not send transactions.
  /// 界面没有 best，不能用此测试单独推断手机进程内 best == finalized。 / There is no best in the interface, and this test cannot be used to infer the best == finalized in the mobile phone process alone.
  func testChainStatusReadOnlyObservation() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    let transactionTab = app.buttons.matching(NSPredicate(format:
      "label CONTAINS %@ AND NOT (label CONTAINS %@)", "交易", "选择交易钱包")).firstMatch
    XCTAssertTrue(transactionTab.waitForExistence(timeout: 20), "交易主导航不可读")
    transactionTab.tap()
    let chainStatus = app.descendants(matching: .any).matching(NSPredicate(format:
      "label BEGINSWITH %@ AND label CONTAINS %@", "公民链", "最终区块")).firstMatch
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      chainStatus.exists && chainStatus.label.contains("连接正常") &&
        self.finalizedHeight(from: chainStatus.label) != nil
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed, "真实链状态未就绪")
    let start = Date()
    var previous: UInt64?
    for _ in 0..<12 {
      let label = chainStatus.label
      let height = try XCTUnwrap(finalizedHeight(from: label), "最终块高度不可读")
      let connected = label.contains("连接正常")
      NSLog("CHAIN_OBSERVATION elapsed_s=%.1f finalized=%llu connected=%d",
        Date().timeIntervalSince(start), height, connected ? 1 : 0)
      XCTAssertTrue(connected, "采样期间链连接不可用")
      if let previous { XCTAssertGreaterThanOrEqual(height, previous, "最终块高度回退") }
      previous = height
      Thread.sleep(forTimeInterval: 3)
    }
  }

  /// 只用于用户当场确认的一次真机交易诊断；测试绝不点击最终“确认”。 / It is only used for a real-machine transaction diagnosis for on-the-spot confirmation by the user; the test will never click on the final "confirmation".
  /// 由 App 自身校验已填表单；不读取输入值、不截图、不记录交易标识。 / The completed form is verified by the App itself; do not read the input value, do not take screenshots, and do not record the transaction identification.
  func testUserConfirmedTransferDiagnostic() throws {
    guard ProcessInfo.processInfo.environment["CITIZENAPP_TRANSFER_DIAGNOSTIC"] == "1" else {
      throw XCTSkip("真实交易诊断只允许在用户当场确认的定向测试中启用")
    }
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.activate()
    guard app.wait(for: .runningForeground, timeout: 20) else {
      NSLog("TRANSFER_DIAG stage=app_unavailable")
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    // 前台进程存在不代表 Flutter 首屏已准备完毕；等待已知路由，避免在启动帧 / The existence of the foreground process does not mean that the first screen of Flutter is ready; wait for the known route to avoid starting the frame.
    // 查到短暂导航后立刻点击失效元素，也不能将启动帧误判为未知二级页面。 / Click the invalid element immediately after finding the short navigation, and do not misjudge the startup frame as an unknown secondary page.
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.buttons["签名交易"].exists ||
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交易")).count > 0 ||
        app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@",
          ["选择交易钱包", "我的钱包", "钱包详情", "账户详情"])).count > 0
    }, object: nil)
    guard XCTWaiter.wait(for: [ready], timeout: 30) == .completed else {
      NSLog("TRANSFER_DIAG stage=route_not_ready")
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    let keyboardDone = app.keyboards.buttons["完成"].firstMatch
    if keyboardDone.exists { keyboardDone.tap() }
    let sign = app.buttons["签名交易"]
    let knownLabels = ["确认交易", "确认", "取消", "稍后再说", "创建钱包", "交易", "签名交易", "我的", "聊天", "扫码失败"]
    for label in knownLabels {
      let count = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", label)
      ).count
      if count > 0 { NSLog("TRANSFER_DIAG stage=known_label kind=%@ count=%d", label, count) }
    }
    NSLog("TRANSFER_DIAG stage=element_count all=%d buttons=%d static=%d other=%d alerts=%d",
          app.descendants(matching: .any).count, app.buttons.count, app.staticTexts.count,
          app.otherElements.count, app.alerts.count)
    let transactionTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "交易")
    ).firstMatch
    // 钱包选择页是 Flutter 路由，返回按钮不属于 UIKit navigationBars。 / The wallet selection page is a Flutter route, and the return button does not belong to UIKit navigationBars.
    // 只在标题准确且页面仅有一个按钮时点击，避免误触钱包或交易确认。 / Only click when the title is accurate and there is only one button on the page to avoid accidentally touching the wallet or transaction confirmation.
    let walletPickerTitle = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "选择交易钱包")
    ).firstMatch
    if walletPickerTitle.exists && app.buttons.count == 1 {
      NSLog("TRANSFER_DIAG stage=return_from_wallet_picker")
      app.buttons.firstMatch.tap()
    } else if !sign.exists && !transactionTab.exists {
      NSLog("TRANSFER_DIAG stage=unknown_nested_page")
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    NSLog("TRANSFER_DIAG stage=surface sign=%d tab=%d keyboard=%d",
          sign.exists ? 1 : 0, transactionTab.exists ? 1 : 0, app.keyboards.count > 0 ? 1 : 0)
    if !sign.exists {
      if transactionTab.exists {
        // Flutter 重建语义树时，按钮惰性查询在 tap 阶段可能失效；使用同次命中的 / When Flutter rebuilds the semantic tree, the button inert query may fail in the tap stage; using the same hit
        // 可见按钮矩形生成 XCTest 坐标，禁止猜坐标或回退点击其他控件。 / It can be seen that the button rectangle generates XCTest coordinates, and it is forbidden to guess the coordinates or click back on other controls.
        let frame = transactionTab.frame
        guard !frame.isEmpty, app.frame.contains(frame) else {
          NSLog("TRANSFER_DIAG stage=transaction_tab_frame_unavailable")
          throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
        }
        app.coordinate(withNormalizedOffset: .zero)
          .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
      }
    }

    // 指标位于表单下方；基线必须全部读到，否则不能把旧交易误认成本次结果。 / The indicator is located below the form; all the baselines must be read, otherwise the old transactions cannot be mistaken for the secondary cost results.
    app.swipeUp()
    guard let initialPending = transactionCount("待确认", in: app),
          let initialConfirmed = transactionCount("已确认", in: app),
          let initialFailed = transactionCount("失败", in: app) else {
      NSLog("TRANSFER_DIAG stage=baseline_missing")
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    app.swipeDown()
    guard sign.waitForExistence(timeout: 20) else {
      NSLog("TRANSFER_DIAG stage=sign_button_missing tab=%d keyboard=%d",
            transactionTab.exists ? 1 : 0, app.keyboards.count > 0 ? 1 : 0)
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    let enabled = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: sign)
    guard XCTWaiter.wait(for: [enabled], timeout: 120) == .completed else {
      NSLog("TRANSFER_DIAG stage=sign_button_disabled")
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    let startedAt = Date()
    NSLog("TRANSFER_DIAG stage=form_ready t=0 pending=%d confirmed=%d failed=%d",
          initialPending, initialConfirmed, initialFailed)
    sign.tap()

    let dialog = app.staticTexts["确认交易"]
    // 余额证明读取有网络等待；观察器必须覆盖该等待，缺失时明确失败。 / There is a network waiting for the reading of the balance certificate; the observer must overwrite the waiting, and it is a clear failure when it is missing.
    guard dialog.waitForExistence(timeout: 120) else {
      NSLog("TRANSFER_DIAG stage=confirmation_not_shown t=%.1f", Date().timeIntervalSince(startedAt))
      for phrase in ["请输入收款地址", "请输入金额", "金额必须大于", "余额不足"] {
        let visible = app.descendants(matching: .any).matching(
          NSPredicate(format: "label CONTAINS %@", phrase)).count > 0
        if visible { NSLog("TRANSFER_DIAG stage=form_validation kind=%@", phrase) }
      }
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    let confirm = app.buttons["确认"].firstMatch
    guard confirm.exists else {
      NSLog("TRANSFER_DIAG stage=confirm_button_missing t=%.1f", Date().timeIntervalSince(startedAt))
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    NSLog("TRANSFER_DIAG stage=awaiting_owner t=%.1f", Date().timeIntervalSince(startedAt))
    let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: dialog)
    guard XCTWaiter.wait(for: [closed], timeout: 300) == .completed else {
      NSLog("TRANSFER_DIAG stage=owner_did_not_confirm")
      throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
    }
    NSLog("TRANSFER_DIAG stage=dialog_closed t=%.1f", Date().timeIntervalSince(startedAt))

    var lastState = "initial"
    var sawConfirmed = false
    var observedFailure = false
    var firstConfirmedAt: Date?
    var scrolledToHistory = false
    let deadline = Date().addingTimeInterval(120)
    while Date() < deadline {
      // 先读提示再滚动，避免滑动操作耗时掩盖短暂拒绝提示；原始语义仅在内存存在。 / Read the prompts before scrolling to avoid the time-consuming sliding operation to cover up the brief rejection prompts; the original semantics only exist in memory.
      let phrases = ["待确认", "已确认", "失败", "签名中", "交易池已拒绝", "交易已完成", "交易已最终失败", "交易发送失败", "交易准备失败", "交易执行失败", "交易异常"]
      let predicate = NSCompoundPredicate(orPredicateWithSubpredicates:
        phrases.map { NSPredicate(format: "label CONTAINS %@", $0) })
      let labels = app.descendants(matching: .any).matching(predicate)
        .allElementsBoundByIndex.map { $0.label }
      let pending = transactionCount("待确认", labels: labels)
      let confirmed = transactionCount("已确认", labels: labels)
      let failed = transactionCount("失败", labels: labels)
      let busy = labels.contains { $0.contains("签名中") }
      let notices = [
        ("pool_rejected", "交易池已拒绝"), ("finalized_success", "交易已完成"),
        ("finalized_failure", "交易已最终失败"), ("send_failure", "交易发送失败"),
        ("prepare_failure", "交易准备失败"), ("execute_failure", "交易执行失败"),
        ("unexpected_failure", "交易异常"),
      ].filter { item in labels.contains { $0.contains(item.1) } }.map { $0.0 }
      if let failed, failed > initialFailed { observedFailure = true }
      if notices.contains("pool_rejected") || notices.contains("finalized_failure") { observedFailure = true }
      // 指标不可见必须明确记为不可读，禁止用基线伪造当前数量。 / Invisible indicators must be clearly recorded as unreadable, and it is forbidden to forge the current quantity with the baseline.
      let state = "pending=\(pending.map { String($0 - initialPending) } ?? "unreadable"),confirmed=\(confirmed.map { String($0 - initialConfirmed) } ?? "unreadable"),failed=\(failed.map { String($0 - initialFailed) } ?? "unreadable"),busy=\(busy ? 1 : 0),notice=\(notices.isEmpty ? "none" : notices.joined(separator: "+"))"
      if state != lastState {
        NSLog("TRANSFER_DIAG stage=history t=%.1f %@", Date().timeIntervalSince(startedAt), state)
        lastState = state
      }
      if let confirmed, confirmed > initialConfirmed, !sawConfirmed {
        sawConfirmed = true
        firstConfirmedAt = Date()
        NSLog("TRANSFER_DIAG stage=finalized t=%.1f", Date().timeIntervalSince(startedAt))
      }
      // 确认后继续观察十秒，保留终态是否反复变化的证据。 / After confirmation, continue to observe for ten seconds to keep the evidence of whether the final state changes repeatedly.
      if let firstConfirmedAt, Date().timeIntervalSince(firstConfirmedAt) >= 10 {
        NSLog("TRANSFER_DIAG stage=observation_complete t=%.1f", Date().timeIntervalSince(startedAt))
        XCTAssertFalse(observedFailure, "交易观察期间出现失败分类或拒绝提示")
        return
      }
      if !scrolledToHistory {
        app.swipeUp()
        scrolledToHistory = true
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    NSLog("TRANSFER_DIAG stage=not_finalized_within_120s")
    throw NSError(domain: "CitizenAppTransferObservationIncomplete", code: 1)
  }

  /// 三处余额的正式包验收：金额只在内存比较，日志仅输出固定步骤与布尔结果。 / The official package acceptance of the three balances: the amount is only compared in memory, and the log only outputs fixed steps and Boolean results.
  /// 不选择新的付款钱包、不触发交易，不附加截图或暴露账户行的原始语义。 / Do not select a new payment wallet, do not trigger transactions, do not attach screenshots or expose the original semantics of the account line.
  func testWalletBalanceSurfacesReadPersistedValues() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    // 本用例在用户交易观察完成后独立执行，重启以验证持久化并从准确主导航开始。 / This use case is executed independently after the user transaction observation is completed, restarts to verify persistence and start from the accurate main navigation.
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))

    func tapObserved(_ element: XCUIElement) -> Bool {
      guard element.waitForExistence(timeout: 10) else { return false }
      let frame = element.frame
      let visibleFrame = frame.intersection(app.frame)
      guard !visibleFrame.isEmpty, !visibleFrame.isNull else {
        NSLog("BALANCE_DIAG stage=frame_unavailable x=%.1f y=%.1f width=%.1f height=%.1f app_width=%.1f app_height=%.1f keyboard=%d",
          frame.minX, frame.minY, frame.width, frame.height, app.frame.width, app.frame.height, app.keyboards.count)
        return false
      }
      app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: visibleFrame.midX, dy: visibleFrame.midY)).tap()
      return true
    }
    func exact(_ text: String) -> XCUIElement {
      app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
    }
    func back() -> Bool {
      tapObserved(app.buttons.matching(NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch)
    }
    func tab(_ label: String) -> XCUIElement? {
      // 排除同词二级入口后要求唯一主Tab；保留惰性查询，不保存会随Flutter重建漂移的列表索引。 / After excluding the secondary entrance of the same word, a unique main Tab is required; keep the lazy query and do not save the list index that will drift with the reconstruction of Flutter.
      let candidates = app.buttons.matching(NSPredicate(format:
        "label CONTAINS %@ AND NOT (label CONTAINS %@) AND NOT (label CONTAINS %@)",
        label, "我的通讯录", "选择交易钱包"))
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        candidates.count == 1
      }, object: nil)
      return XCTWaiter.wait(for: [ready], timeout: 10) == .completed ? candidates.firstMatch : nil
    }
    func decimal(in text: String) -> String? {
      guard let regex = try? NSRegularExpression(pattern: #"[0-9][0-9,]*\.[0-9]{2}"#),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let range = Range(match.range, in: text) else { return nil }
      return String(text[range])
    }
    func availableBalance() -> String? {
      let value = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", "钱包可用余额：")).firstMatch
      guard value.waitForExistence(timeout: 15) else { return nil }
      let parts = value.label.components(separatedBy: "钱包可用余额：")
      return parts.count > 1 ? decimal(in: parts[1]) : nil
    }
    func totalBalance() -> String? {
      // 热钱包进入“账户详情”，total显示在“充值”列；冷钱包才使用“链上余额”标题。 / The hot wallet enters "Account Details", and the total is displayed in the "Recharge" column; the cold wallet only uses the title of "on-chain balance".
      // 已有余额必须在详情出现后直接可读；只检查该列，不轮询金额等待网络补齐。 / The existing balance must be readable directly after the details appear; only check the column, do not poll the amount and wait for the network to complete it.
      for title in ["充值", "链上余额"] {
          let header = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", title)).firstMatch
          guard header.exists else { continue }
          let parts = header.label.components(separatedBy: title)
          if parts.count > 1, let value = decimal(in: parts[1]) {
            return value
          }
          let titleFrame = header.frame
          let values = app.descendants(matching: .any).matching(
            NSPredicate(format: "label MATCHES %@", #"[0-9][0-9,]*\.[0-9]{2}(\s*元)?"#))
            .allElementsBoundByIndex.filter {
              $0.frame.midY > titleFrame.midY &&
              $0.frame.midY - titleFrame.midY < 100 &&
              abs($0.frame.midX - titleFrame.midX) < 50
            }.sorted { $0.frame.midY < $1.frame.midY }
          if let label = values.first?.label, let value = decimal(in: label) {
            return value
          }
      }
      return nil
    }
    func rowBalance(_ row: XCUIElement) -> String? {
      // Flutter 在 iOS 上把有独立标识的金额暴露为并列节点。按实际钱包行矩形 / Flutter exposes the amount with independent identification as a juxtaposed node on iOS. Rectangle according to the actual wallet
      // 定位唯一金额，不假设无障碍父子关系，不输出金额或用金额构造查询。 / Locate the unique amount, do not assume a barrier-free parent-child relationship, do not output the amount or use the amount to construct the query.
      let frame = row.frame
      let values = app.descendants(matching: .any).matching(identifier: "wallet-balance")
        .allElementsBoundByIndex.filter { frame.contains($0.frame) }
      guard values.count == 1 else {
        NSLog("BALANCE_DIAG stage=row_balance_nodes count=%d", values.count)
        return nil
      }
      return decimal(in: values[0].label)
    }
    func waitForDetail() -> Bool {
      app.descendants(matching: .any).matching(NSPredicate(format:
        "label IN %@", ["账户详情", "钱包详情"])).firstMatch.waitForExistence(timeout: 10)
    }

    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交易"))
      .firstMatch.waitForExistence(timeout: 20))
    XCTAssertTrue(tapObserved(try XCTUnwrap(tab("交易"), "交易Tab不可读")))
    let free = try XCTUnwrap(availableBalance(), "交易余额不可读")
    NSLog("BALANCE_DIAG stage=transaction_available present=1")
    for visit in 0..<2 {
      XCTAssertTrue(tapObserved(app.buttons["选择交易钱包"]))
      XCTAssertTrue(exact("选择交易钱包").waitForExistence(timeout: 10))
      // 只等待钱包行出现；行出现时已有余额必须可读，禁止等待链查询后才判通过。 / Just wait for the wallet line to appear; when the line appears, the existing balance must be readable, and it is forbidden to wait for the chain query before it is approved.
      let walletRows = app.descendants(matching: .any).matching(NSPredicate(format:
        "identifier IN %@", ["wallet-hot-row", "wallet-cold-row"]))
      XCTAssertTrue(walletRows.firstMatch.waitForExistence(timeout: 10))
      // 钱包行出现后立即读取固定余额节点；不轮询金额，也不把 XCTest 语义查询耗时 / Read the fixed balance node immediately after the wallet bank appears; do not poll the amount, and do not take time to query XCTest semantics.
      // 当成网络加载耗时。一秒 predicate 等待会在实际相等时仍因查询调度超时报失败。 / It takes time to load the network. The one-second predicate wait will still fail due to the query scheduling timeout when it is actually equal.
      let amounts = app.descendants(matching: .any).matching(identifier: "wallet-balance")
        .allElementsBoundByIndex.compactMap { decimal(in: $0.label) }
      let matching = amounts.contains(free)
      NSLog("BALANCE_DIAG stage=picker_rows count=%d matched=%d", amounts.count, matching ? 1 : 0)
      // 只断言布尔结果，禁止XCTAssertEqual将真实金额写入失败消息。 / Only assertions Boolean results, prohibiting XCTASassertEqual from writing the real amount into the failure message.
      XCTAssertTrue(matching, "钱包选择页未显示交易余额")
      NSLog("BALANCE_DIAG stage=picker visit=%d matched=1", visit)
      XCTAssertTrue(back())
      XCTAssertTrue(availableBalance() == free, "返回交易页余额不一致")
    }
    XCTAssertTrue(tapObserved(try XCTUnwrap(tab("我的"), "我的Tab不可读")))
    NSLog("BALANCE_DIAG stage=my_tab")
    // 入口的标题与副标题可能合并为一个Flutter语义节点。 / The title and subtitle of the entrance may be combined into a Flutter semantic node.
    XCTAssertTrue(tapObserved(app.descendants(matching: .any).matching(NSPredicate(format:
      "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)", "钱包", "钱包", "管理账户")).firstMatch))
    NSLog("BALANCE_DIAG stage=wallet_list")
    XCTAssertTrue(exact("我的钱包").waitForExistence(timeout: 15))
    let defaultRow = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "默认")).firstMatch
    // 冷钱包使用固定类型标识定位，读取金额仅留在内存，不打印真实行内容。 / The cold wallet uses a fixed type identification position, and the reading amount is only left in the memory, and the real line content is not printed.
    let coldRow = app.descendants(matching: .any).matching(identifier: "wallet-cold-row").firstMatch
    XCTAssertTrue(coldRow.waitForExistence(timeout: 10), "缺少本次冷钱包余额验收前置条件")
    let coldAmount = try XCTUnwrap(rowBalance(coldRow), "冷钱包卡片首次出现时余额不可读")
    XCTAssertTrue(tapObserved(coldRow))
    XCTAssertTrue(waitForDetail())
    let coldTotal = try XCTUnwrap(totalBalance(), "冷钱包详情已有余额不可读")
    XCTAssertTrue(back())
    XCTAssertTrue(exact("我的钱包").waitForExistence(timeout: 10))
    XCTAssertTrue(rowBalance(coldRow) == coldAmount, "冷钱包列表重进余额不一致")
    XCTAssertTrue(tapObserved(coldRow))
    XCTAssertTrue(waitForDetail())
    XCTAssertTrue(totalBalance() == coldTotal, "冷钱包详情重进余额不一致")
    XCTAssertTrue(back())
    XCTAssertTrue(exact("我的钱包").waitForExistence(timeout: 10))
    NSLog("BALANCE_DIAG stage=cold_wallet_reentry matched=1")
    XCTAssertTrue(tapObserved(defaultRow))
    XCTAssertTrue(waitForDetail())
    let total = try XCTUnwrap(totalBalance(), "充值区域链上余额不可读")
    NSLog("BALANCE_DIAG stage=wallet_total present=1")
    XCTAssertTrue(back())
    XCTAssertTrue(exact("我的钱包").waitForExistence(timeout: 10))
    XCTAssertTrue(tapObserved(defaultRow))
    XCTAssertTrue(waitForDetail())
    XCTAssertTrue(totalBalance() == total, "钱包详情重进余额不一致")
    NSLog("BALANCE_DIAG stage=wallet_reentry matched=1")
    XCTAssertTrue(back())
    // 每次返回先确认准确目标页，避免Flutter转场未结束时连续点中同一个返回按钮。 / Confirm the exact target page first for each return, so as to avoid the same return button in the consecutive point before the end of the Flutter transition.
    XCTAssertTrue(exact("我的钱包").waitForExistence(timeout: 10))
    XCTAssertTrue(back())
    XCTAssertTrue(tapObserved(try XCTUnwrap(tab("交易"), "交易Tab不可读")))
    XCTAssertTrue(availableBalance() == free, "交易Tab重进余额不一致")
    // 重启正式App验证落盘读取；不继承原生诊断环境，不触发新的交易。 / Restart the official App to verify the landing disk reading; do not inherit the native diagnostic environment and do not trigger new transactions.
    app.launch()
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交易"))
      .firstMatch.waitForExistence(timeout: 20))
    XCTAssertTrue(tapObserved(try XCTUnwrap(tab("交易"), "重启后交易Tab不可读")))
    XCTAssertTrue(availableBalance() == free, "重启后交易余额不一致")
    NSLog("BALANCE_DIAG stage=relaunch matched=1")
    NSLog("BALANCE_DIAG stage=completed")
  }

  /// 只读取固定状态名后面的整数；不得枚举或输出交易记录的其他语义值。 / Only read the integers after the fixed status name; do not enumerate or output other semantic values of the transaction record.
  private func transactionCount(_ status: String, in app: XCUIApplication) -> Int? {
    let candidates = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", status)
    )
    return transactionCount(status, labels: (0..<min(candidates.count, 12)).map {
      candidates.element(boundBy: $0).label
    })
  }

  /// 同一次采样复用内存语义，避免分别查询三态造成额外采样间隔。 / The same sampling reuses memory semantics to avoid additional sampling intervals caused by querying the three states separately.
  private func transactionCount(_ status: String, labels: [String]) -> Int? {
    let pattern = NSRegularExpression.escapedPattern(for: status) + #"\s+([0-9]+)"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    for label in labels {
      let fullRange = NSRange(label.startIndex..<label.endIndex, in: label)
      guard let match = regex.firstMatch(in: label, range: fullRange),
            let range = Range(match.range(at: 1), in: label),
            let count = Int(label[range]) else { continue }
      return count
    }
    return nil
  }

  /// 已结束交易的只读回读：仅输出三类状态数量和固定提示是否存在，不再触发签名或广播。 / Read-only return of the closed transaction: only output the number of three types of status and whether the fixed prompt exists, and no longer trigger the signature or broadcast.
  func testTransferStatusReadOnlyDiagnostic() throws {
    guard ProcessInfo.processInfo.environment["CITIZENAPP_TRANSFER_DIAGNOSTIC"] == "1" else {
      throw XCTSkip("真实交易诊断只允许在用户当场确认的定向测试中启用")
    }
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    // 仅在诊断包更新后的定向验收重启一次，后续交易用例继续复用原进程和表单。 / Only the directional acceptance will be restarted once after the diagnostic package is updated, and the subsequent transaction use cases will continue to reuse the original process and form.
    if ProcessInfo.processInfo.environment["CITIZENAPP_RELAUNCH_DIAGNOSTIC"] == "1" {
      app.launchEnvironment["CITIZENSDK_TRANSACTION_DIAGNOSTICS"] = "1"
      app.launch()
    } else {
      app.activate()
    }
    guard app.wait(for: .runningForeground, timeout: 20) else {
      NSLog("TRANSFER_READBACK stage=app_unavailable")
      return
    }
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.buttons["重试"].exists || app.buttons["签名交易"].exists ||
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交易")).count > 0
    }, object: nil)
    _ = XCTWaiter.wait(for: [ready], timeout: 30)
    // 标题白名单来自产品源码固定文案，只回报序号；未知标签和用户内容永不输出。 / The title white list comes from the fixed copy of the product source code, and only returns the serial number; unknown labels and user content will never be output.
    let allowedTitles = (ProcessInfo.processInfo.environment["CITIZENAPP_DIAGNOSTIC_TITLES"] ?? "")
      .components(separatedBy: "\n").filter { !$0.isEmpty }
    let titlePredicate = NSCompoundPredicate(orPredicateWithSubpredicates:
      allowedTitles.map { NSPredicate(format: "label CONTAINS %@", $0) })
    let visibleLabels = app.descendants(matching: .any).matching(titlePredicate)
      .allElementsBoundByIndex.map { $0.label }
    for (index, title) in allowedTitles.enumerated() {
      if visibleLabels.contains(where: { $0.contains(title) }) {
        NSLog("TRANSFER_READBACK title_index=%d", index)
      }
    }
    if let regex = try? NSRegularExpression(pattern: #"CitizenSdkException\(([A-Za-z]+)(?:/([A-Za-z]+))?(?:@([A-Za-z]+))?"#) {
      for label in visibleLabels {
        let range = NSRange(label.startIndex..<label.endIndex, in: label)
        if let match = regex.firstMatch(in: label, range: range),
           let code = Range(match.range(at: 1), in: label) {
          NSLog("TRANSFER_READBACK sdk_code=%@", String(label[code]))
          for (index, name) in [(2, "stage"), (3, "method")] {
            if let range = Range(match.range(at: index), in: label) {
              NSLog("TRANSFER_READBACK sdk_%@=%@", name, String(label[range]))
            }
          }
        }
      }
    }
    if visibleLabels.contains(where: { $0.hasPrefix("本地钱包读取失败") }),
       app.buttons.count == 1, app.buttons["重试"].exists {
      NSLog("TRANSFER_READBACK stage=retry_wallet_gate")
      app.buttons["重试"].tap()
      _ = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交易"))
        .firstMatch.waitForExistence(timeout: 20)
    }
    let walletPickerTitle = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "选择交易钱包")
    ).firstMatch
    if walletPickerTitle.exists && app.buttons.count == 1 {
      app.buttons.firstMatch.tap()
      NSLog("TRANSFER_READBACK stage=return_from_wallet_picker")
    }
    let transactionTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "交易")
    ).firstMatch
    if !app.buttons["签名交易"].exists && transactionTab.exists {
      transactionTab.tap()
      NSLog("TRANSFER_READBACK stage=open_transaction_tab")
    }
    // 三态指标在签名按钮下方；XCTest 只枚举可见无障碍元素，先滚到卡片底部。 / The three-state indicator is below the signature button; XCTest only enumerates the visible barrier-free elements and rolls to the bottom of the card first.
    app.swipeUp()
    NSLog("TRANSFER_READBACK stage=surface all=%d buttons=%d static=%d",
          app.descendants(matching: .any).count, app.buttons.count, app.staticTexts.count)
    NSLog("TRANSFER_READBACK stage=controls sign=%d tab=%d picker=%d",
          app.buttons["签名交易"].exists ? 1 : 0, transactionTab.exists ? 1 : 0,
          walletPickerTitle.exists ? 1 : 0)
    for status in ["待确认", "已确认", "失败"] {
      let candidates = app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", status)
      ).count
      NSLog("TRANSFER_READBACK metric_candidates=%@ count=%d", status, candidates)
      if let count = transactionCount(status, in: app) {
        NSLog("TRANSFER_READBACK metric=%@ count=%d", status, count)
      } else {
        NSLog("TRANSFER_READBACK metric=%@ absent=1", status)
      }
    }
    for (kind, phrase) in [
      ("pool_rejected", "交易池已拒绝"),
      ("finalized_success", "交易已完成"),
      ("finalized_failure", "交易已最终失败"),
      ("send_failure", "交易发送失败"),
    ] {
      let visible = app.descendants(matching: .any).matching(
        NSPredicate(format: "label BEGINSWITH %@", phrase)
      ).firstMatch.exists
      NSLog("TRANSFER_READBACK notice=%@ visible=%d", kind, visible ? 1 : 0)
    }
  }

  /// 真机首进扫码页必须持续收到摄像预览；仅在内存比较扫码框中心像素，绝不保存画面。 / When entering the scanning page of the real machine for the first time, you must continue to receive the camera preview; only compare the central pixels of the scanning box in the memory, and never save the screen.
  /// 临时提示可能在 XCTest 的 tap 返回前消失，因此以白屏和连续帧作为验收依据。 / Temporary prompts may disappear before the tap of XCTest returns, so white screens and continuous frames are used as the basis for acceptance.
  func testTransactionScannerFirstEntryKeepsLivePreview() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let transactionTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "交易")
    ).firstMatch
    XCTAssertTrue(transactionTab.waitForExistence(timeout: 20))
    transactionTab.tap()

    let scanButton = app.buttons["扫码填入收款地址"]
    XCTAssertTrue(scanButton.waitForExistence(timeout: 10))
    scanButton.tap()
    try assertLiveScannerPreview(in: app, title: "扫码填入收款地址")

    // 同一引擎第二次进入仍须可用，防止首个纹理释放遗漏。 / The same engine must still be available for the second entry to prevent the first texture release from missing.
    // 扫码页为 Flutter 路由，返回控件属于语义树，不是 UIKit UINavigationBar。 / The scanning page is a Flutter route, and the return control belongs to the semantic tree, not UIKit UINavigationBar.
    let backButton = app.buttons.matching(
      NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch
    XCTAssertTrue(backButton.waitForExistence(timeout: 10))
    backButton.tap()
    XCTAssertTrue(scanButton.waitForExistence(timeout: 10))
    scanButton.tap()
    try assertLiveScannerPreview(in: app, title: "扫码填入收款地址")
  }

  /// 冷钱包只进入扫码页读取相机预览，不读取或导入任何账户码。 / The cold wallet only enters the scanning page to read the camera preview, and does not read or import any account code.
  func testColdWalletImportScannerFirstEntryKeepsLivePreview() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let myTab = app.buttons.matching(NSPredicate(format:
      "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")).firstMatch
    XCTAssertTrue(myTab.waitForExistence(timeout: 20))
    myTab.tap()
    let walletEntry = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)",
        "钱包", "钱包", "管理账户")
    ).firstMatch
    XCTAssertTrue(walletEntry.waitForExistence(timeout: 10))
    walletEntry.tap()
    XCTAssertTrue(app.staticTexts["我的钱包"].waitForExistence(timeout: 15))

    let addEntry = app.buttons["添加账户 / 导入冷钱包"]
    if addEntry.waitForExistence(timeout: 5) && addEntry.isEnabled {
      addEntry.tap()
    }
    // 底部 ListTile 将标题和副标题合并为一个可点击语义节点。 / ListTile at the bottom combines the title and subtitle into a clickable semantic node.
    let coldImport = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "导入冷钱包")).firstMatch
    XCTAssertTrue(coldImport.waitForExistence(timeout: 10))
    coldImport.tap()
    XCTAssertTrue(app.staticTexts["导入冷钱包"].waitForExistence(timeout: 10))
    let scanButton = app.buttons["扫码填入账户"]
    XCTAssertTrue(scanButton.waitForExistence(timeout: 10))
    scanButton.tap()
    try assertLiveScannerPreview(in: app, title: "扫描钱包二维码")
  }

  /// 通讯录只验证扫码页摄像预览，不识别二维码或写联系人关系。 / The address book only verifies the camera preview of the scanning page, and does not recognize the QR code or write the contact relationship.
  func testContactScannerFirstEntryKeepsLivePreview() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let myTab = app.buttons.matching(NSPredicate(format:
      "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")).firstMatch
    XCTAssertTrue(myTab.waitForExistence(timeout: 20))
    myTab.tap()
    let contactsEntry = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "通讯录", "通讯录\n")
    ).firstMatch
    XCTAssertTrue(contactsEntry.waitForExistence(timeout: 10))
    contactsEntry.tap()
    XCTAssertTrue(app.staticTexts["我的通讯录"].waitForExistence(timeout: 15))
    let scanButton = app.buttons["扫码添加联系人"]
    XCTAssertTrue(scanButton.waitForExistence(timeout: 10))
    scanButton.tap()
    // 此入口先异步验真身份；分别观察打开、固定拒绝提示与超时，避免把等待误报为相机故障。 / This entrance first asynchronous authentication identity; observe the opening, fixed rejection prompt and timeout respectively to avoid waiting as a camera failure.
    let scanPage = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "扫码添加好友")).firstMatch
    let started = Date()
    var gate = "pending"
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      if scanPage.exists { gate = "opened"; return true }
      for (kind, phrase) in [
        ("identity_failed", "暂时无法验证身份，请稍后重试"),
        ("wallet_missing", "请先在「我的 → 我的钱包」创建热钱包"),
        ("identity_unregistered", "注册身份"),
      ] {
        if app.descendants(matching: .any).matching(
          NSPredicate(format: "label == %@", phrase)).firstMatch.exists {
          gate = kind
          return true
        }
      }
      return false
    }, object: nil)
    if XCTWaiter.wait(for: [ready], timeout: 60) != .completed { gate = "timeout" }
    NSLog("CONTACT_SCAN_GATE result=%@ elapsed_s=%.1f", gate, Date().timeIntervalSince(started))
    XCTAssertFalse(app.alerts["初始化本机聊天设备"].exists, "内部准备不得弹出初始化确认")
    XCTAssertEqual(gate, "opened", "通讯录扫码前置条件未通过，不能进行相机验收")
    try assertLiveScannerPreview(in: app, title: "扫码添加好友")
  }

  /// 三个入口共用同一真机像素门禁；临时提示可能早于 XCTest 的点击回执消失。 / The three entrances share the same real-machine pixel access control; the temporary prompt may disappear earlier than the click receipt of XCTest.
  private func assertLiveScannerPreview(in app: XCUIApplication, title: String) throws {
    let page = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", title)).firstMatch
    guard page.waitForExistence(timeout: 10) else {
      // 等待结束后再读取固定前置状态，避免在身份查询尚未返回时漏掉提示。 / Read the fixed front-end state after waiting to avoid missing the prompt when the identity query has not been returned.
      // 只报告源码固定文案；禁止操作身份注册或输出未知页面内容。 / Only report the source code fixed copy; it is forbidden to operate identity registration or output unknown page content.
      for phrase in ["暂时无法验证身份，请稍后重试", "注册身份", "我的通讯录",
                     "导入冷钱包", "扫码添加好友", "扫描钱包二维码"] {
        if app.descendants(matching: .any).matching(
          NSPredicate(format: "label CONTAINS %@", phrase)).firstMatch.exists {
          NSLog("SCANNER_GATE kind=%@", phrase)
        }
      }
      XCTFail("预期扫码页未出现，不能进行相机验收")
      return
    }

    var previous: [UInt8]?
    var liveFrames = false
    var sawFailure = false
    var samples = 0
    var whiteSamples = 0
    var darkSamples = 0
    let deadline = Date().addingTimeInterval(12)
    while Date() < deadline {
      sawFailure = sawFailure || app.staticTexts["扫码失败"].exists
      let current = try scanCenterPixels(in: app)
      samples += 1
      if scanCenterIsWhite(current) { whiteSamples += 1 }
      // 只记录近黑/近白类别与帧数，不记录或导出任何可还原画面的像素。 / Only record near-black/near-white categories and frames, and do not record or export any pixels that can be restored.
      let dark = stride(from: 0, to: current.count, by: 4).filter {
        current[$0] < 10 && current[$0 + 1] < 10 && current[$0 + 2] < 10
      }.count
      if dark * 10 >= (current.count / 4) * 9 { darkSamples += 1 }
      if let previous, !scanCenterIsWhite(current), scanCenterChanged(previous, current) {
        liveFrames = true
        break
      }
      previous = current
      Thread.sleep(forTimeInterval: 0.35)
    }
    NSLog("SCANNER_PREVIEW samples=%d white=%d dark=%d changed=%d failure=%d",
          samples, whiteSamples, darkSamples, liveFrames ? 1 : 0, sawFailure ? 1 : 0)
    XCTAssertFalse(sawFailure, "\(title)首次打开显示了设备失败提示")
    XCTAssertTrue(liveFrames, "\(title)首次打开未持续输出摄像头画面")
  }

  /// 只下采样无文字的扫码框中央区域并返回瞬时RGB值；原始画面不进入附件、日志或磁盘。 / Only the central area of the scanning box without text is sampled and the instantaneous RGB value is returned; the original screen does not enter the attachment, log or disk.
  private func scanCenterPixels(in app: XCUIApplication) throws -> [UInt8] {
    let image = try XCTUnwrap(app.screenshot().image.cgImage)
    let crop = CGRect(
      x: CGFloat(image.width) * 0.38,
      y: CGFloat(image.height) * 0.41,
      width: CGFloat(image.width) * 0.24,
      height: CGFloat(image.height) * 0.12
    ).integral
    let center = try XCTUnwrap(image.cropping(to: crop))
    let side = 24
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard let context = CGContext(
        data: bytes.baseAddress,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return false }
      context.interpolationQuality = .low
      context.draw(center, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    XCTAssertTrue(drawn, "无法在内存中读取扫码框中心像素")
    return pixels
  }

  private func scanCenterIsWhite(_ pixels: [UInt8]) -> Bool {
    let count = pixels.count / 4
    let white = stride(from: 0, to: pixels.count, by: 4).filter {
      pixels[$0] > 245 && pixels[$0 + 1] > 245 && pixels[$0 + 2] > 245
    }.count
    return white * 10 >= count * 9
  }

  private func scanCenterChanged(_ previous: [UInt8], _ current: [UInt8]) -> Bool {
    guard previous.count == current.count else { return false }
    var difference = 0
    for index in stride(from: 0, to: current.count, by: 4) {
      for channel in 0..<3 {
        difference += abs(Int(current[index + channel]) - Int(previous[index + channel]))
      }
    }
    return difference > (current.count / 4) * 2
  }

  /// 正式钱包页只读验收列表、菜单、重命名弹窗及取消；交互属于 App 原页面。 / Perform read-only acceptance checks on the production wallet page's list, menus, rename dialog, and cancellation; all interactions use the app's existing page.
  /// 不读取或改变钱包名称，不执行创建、导入、追加、删除、签名或私钥显示，不保留截图。 / Do not read or change the wallet name, do not create, import, add, delete, sign or display private key, and do not keep screenshots.
  func testWalletPagePreservesPublicSurfaceAndAvailableSdkEntry() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)

    let myTab = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@ AND NOT (label CONTAINS %@)", "我的", "我的通讯录")
    ).firstMatch
    XCTAssertTrue(myTab.waitForExistence(timeout: 20), "找不到我的主导航入口")
    myTab.tap()

    let walletEntry = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@ OR (label CONTAINS %@ AND label CONTAINS %@)",
        "钱包", "钱包", "管理账户")
    ).firstMatch
    XCTAssertTrue(walletEntry.waitForExistence(timeout: 10), "我的页缺少钱包入口")
    walletEntry.tap()
    XCTAssertTrue(app.staticTexts["我的钱包"].waitForExistence(timeout: 15))

    let addEntry = app.buttons["添加账户 / 导入冷钱包"]
    XCTAssertTrue(addEntry.waitForExistence(timeout: 10), "钱包页缺少原添加入口")

    // 热账户与冷钱包的菜单和弹窗分别验证；只取消，不读取输入框现值。 / The menu and pop-up window of the hot account and the cold wallet are verified separately; only cancel, do not read the current value of the input box.
    let hotMenu = app.buttons["账户操作"].firstMatch
    XCTAssertTrue(hotMenu.waitForExistence(timeout: 10), "缺少热账户验收条件")
    hotMenu.tap()
    // Flutter 菜单项可能是 button，而不是 staticText；按固定文案查询全部语义类型。 / The Flutter menu item may be button, not staticText; query all semantic types according to the fixed copy.
    XCTAssertTrue(app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "扫一扫")).firstMatch.waitForExistence(timeout: 5))
    let rename = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "重命名")).firstMatch
    XCTAssertTrue(rename.waitForExistence(timeout: 5))
    rename.tap()
    XCTAssertTrue(app.staticTexts["重命名账户"].waitForExistence(timeout: 5))
    app.buttons["取消"].tap()
    XCTAssertTrue(app.staticTexts["我的钱包"].waitForExistence(timeout: 10))
    NSLog("WALLET_UI stage=hot_rename_cancel passed=1")

    let coldRow = app.descendants(matching: .any).matching(identifier: "wallet-cold-row").firstMatch
    // 钱包列表按需渲染；首屏没有节点不能证明不存在冷钱包，先滚动定位，不读取账户内容。 / The wallet list is rendered on demand; the absence of nodes on the first screen cannot prove that there is no cold wallet. Scroll and locate first, and do not read the account content.
    var swipes = 0
    while swipes < 12 && (!coldRow.exists || !app.frame.contains(coldRow.frame)) {
      app.swipeUp()
      swipes += 1
    }
    let coldVisible = coldRow.exists && app.frame.contains(coldRow.frame)
    NSLog("WALLET_UI stage=cold_lookup visible=%d swipes=%d", coldVisible ? 1 : 0, swipes)
    XCTAssertTrue(coldVisible, "滚动后仍未定位冷钱包卡片，不能完成该项验收")
    let coldFrame = coldRow.frame
    // 原冷钱包卡片右侧仅有一个小尺寸菜单按钮；按已呈现卡片边界定位，禁止按名称查询。 / There is only a small menu button on the right side of the original cold wallet card; according to the positioning of the displayed card boundary, it is forbidden to query by name.
    let coldMenus = app.buttons.allElementsBoundByIndex.filter {
      coldFrame.contains($0.frame) && $0.frame.width < coldFrame.width / 2
    }
    XCTAssertEqual(coldMenus.count, 1, "冷钱包菜单定位不唯一")
    coldMenus[0].tap()
    XCTAssertTrue(rename.waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "删除钱包")).firstMatch.exists)
    rename.tap()
    XCTAssertTrue(app.staticTexts["重命名钱包"].waitForExistence(timeout: 5))
    app.buttons["取消"].tap()
    XCTAssertTrue(app.staticTexts["我的钱包"].waitForExistence(timeout: 10))
    NSLog("WALLET_UI stage=cold_rename_cancel passed=1")

    let back = app.buttons.matching(NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 5))
    back.tap()
    XCTAssertTrue(chatTab(in: app).waitForExistence(timeout: 10))
    NSLog("WALLET_UI stage=return_main passed=1")
  }

  /// 创作者页必须使用「我的」已持有的本地身份/会员展示态立即出首帧， / The creator page must use the local identity/member display state held by "My" to immediately output the first frame.
  /// 不得把 Worker 或链上读取放在路由打开的关键路径。 / Worker or on-chain reading must not be placed in the key path of the route open.
  func testCreatorPageDisplaysImmediatelyFromMyTab() throws {
    let app = try openExistingAccountServices()

    let creatorEntry = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "创作者")
    ).firstMatch
    XCTAssertTrue(creatorEntry.waitForExistence(timeout: 10), "我的页缺少创作者入口")

    let started = ProcessInfo.processInfo.systemUptime
    creatorEntry.tap()
    // Flutter将卡片标题、说明和动作合并为语义节点；仍须确认已离开“我的”。 / Flutter combines the card title, description and action into a semantic node; it must still be confirmed that it has left "My".
    let creatorSurface = app.descendants(matching: .any).matching(NSPredicate(
      format: "label CONTAINS %@", "我的创作者会员")).firstMatch
    let creatorTitle = app.staticTexts["创作者"]
    // 单一内容节点承担1秒要求；标题/页面归属随后独立核对，不混入多次IPC查询。 / A single content node undertakes the 1-second requirement; the title/page attribution is then independently checked, and multiple IPC queries are not mixed in.
    let ready = creatorSurface.waitForExistence(timeout: 1)
    let immediate = ready && ProcessInfo.processInfo.systemUptime - started <= 1
    NSLog("CREATOR_UI immediate=%d page=%d structure=%d",
      immediate ? 1 : 0, creatorTitle.exists ? 1 : 0, creatorSurface.exists ? 1 : 0)
    XCTAssertTrue(
      immediate,
      "创作者页没有在 1 秒内显示管理页结构"
    )
    XCTAssertTrue(creatorTitle.exists, "内容不属于实际创作者页")
    XCTAssertTrue(creatorSurface.isHittable, "创作者原结构不可交互")
    XCTAssertFalse(app.staticTexts["正在连接聊天服务"].exists)
    XCTAssertFalse(app.staticTexts["同步中"].exists)
    XCTAssertFalse(app.staticTexts["状态同步中"].exists)
    XCTAssertFalse(app.staticTexts["正在同步会员档"].exists)
    // 此验收只保留固定布尔结果，不保存真实账户页面截图。 / This acceptance only retains fixed Boolean results, and does not save screenshots of the real account page.
  }

  private func attachScreenshot(_ app: XCUIApplication, name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func finalizedHeight(from label: String) -> UInt64? {
    guard let range = label.range(of: #"最终区块 [0-9]+"#, options: .regularExpression) else {
      return nil
    }
    return UInt64(label[range].split(separator: " ").last ?? "")
  }

  private func walletGateCreate(in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label == %@", "创建钱包")).firstMatch
  }

  /// 只读检查机构页面和侧滑返回；不点击管理员激活、订阅或任何签名操作。 / Read-only check the agency page and slide back; do not click the administrator to activate, subscribe or any signature operation.
  func testInstitutionDetailsInteractiveBackWithoutExtraAdminActions() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch()
    dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    let citizen = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "公民")).firstMatch
    XCTAssertTrue(citizen.waitForExistence(timeout: 10)); citizen.tap()
    let governance = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "治理")).firstMatch
    XCTAssertTrue(governance.waitForExistence(timeout: 10)); governance.tap()
    let institution = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "国家储委会")).firstMatch
    XCTAssertTrue(institution.waitForExistence(timeout: 10)); institution.tap()
    let admins = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "管理员")).firstMatch
    XCTAssertTrue(admins.waitForExistence(timeout: 15))
    let count = app.descendants(matching: .any).matching(NSPredicate(
      format: "label MATCHES %@", "(?s).*共 [1-9][0-9]* 位管理员.*")).firstMatch
    XCTAssertTrue(count.waitForExistence(timeout: 30), "已知有管理员的机构未显示真实正人数")
    XCTAssertFalse(app.buttons["刷新管理员"].exists)
    XCTAssertFalse(app.buttons["重试"].exists)
    XCTAssertFalse(app.staticTexts["岗位信息暂不可用"].exists)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.4)).press(forDuration: 0.1,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)))
    XCTAssertTrue(admins.waitForExistence(timeout: 5), "取消侧滑后应保留机构详情")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.4)).press(forDuration: 0.1,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.4)))
    XCTAssertTrue(governance.waitForExistence(timeout: 10), "机构详情侧滑后应回到治理列表")
    NSLog("INSTITUTION_UI interactive_back=1 extra_admin_actions=0")
  }

  /// 仅消费设备已有的多热账户条件；不新增账户、不选择付款源、不输出行内容。 / Only consume the existing multi-hot account conditions of the device; do not add new accounts, do not select the payment source, and do not output line content.
  func testTradeWalletPickerShowsExistingHotAccounts() throws {
    let app = try openExistingWallet()
    XCTAssertTrue(hotAccountBadges(in: app).firstMatch.waitForExistence(timeout: 10),
      "未取得原热账户卡片，不能当作多账户条件不足")
    let original = observedHotAccountIndices(in: app)
    guard original.count >= 2 else {
      throw XCTSkip("本轮滚动未观察到至少两个已有热账户，多账户未覆盖；不新增账户")
    }
    let back = app.buttons.matching(NSPredicate(format: "label IN %@", ["返回", "Back"])).firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
    let trade = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交易")).firstMatch
    XCTAssertTrue(trade.waitForExistence(timeout: 10)); trade.tap()
    let picker = app.buttons["选择交易钱包"]
    XCTAssertTrue(picker.waitForExistence(timeout: 10)); picker.tap()
    XCTAssertTrue(app.staticTexts["选择交易钱包"].waitForExistence(timeout: 10))
    XCTAssertTrue(hotAccountBadges(in: app).firstMatch.waitForExistence(timeout: 10))
    let selectable = observedHotAccountIndices(in: app)
    XCTAssertTrue(original.isSubset(of: selectable), "已有热账户在交易选择页缺失或被折叠")
    NSLog("WALLET_PICKER_UI multiple_existing_hot_accounts=1")
  }

  /// 只读取本地金额输入和网络弹窗；确认支付会开始签名，因此本用例不点击链。 / Inspect only the local amount input and network dialog; selecting a chain starts signing, so this test never selects a chain.
  func testTopupConfigAndPackagesWithoutOpeningPayment() throws {
    let app = try openExistingWallet()
    let row = hotAccountBadges(in: app).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10)); row.tap()
    for token in ["USDC", "USDT"] {
      let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "充值", token)).firstMatch
      XCTAssertTrue(entry.waitForExistence(timeout: 10)); entry.tap()
      for label in ["充值金额", "支付网络"] {
        XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 10))
      }
      XCTAssertTrue(app.textFields["请输入充值金额"].exists)
      XCTAssertTrue(app.staticTexts["充值1美元获得1000元公民币，充值仅限1000的整数倍。"].exists)
      XCTAssertTrue(app.staticTexts["0.00\(token)"].exists)
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["以太坊"].exists)
      XCTAssertTrue(app.staticTexts["支付金额"].exists)
      XCTAssertTrue(app.buttons["确认支付"].exists)
      XCTAssertFalse(app.buttons["确认支付"].isEnabled)
      XCTAssertFalse(app.webViews.firstMatch.exists)
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
    }
  }

  /// 只检查固定MetaMask说明；不确认支付，不签名、建单或打开钱包。 / Only check the fixed MetaMask instructions; do not click on the chain, do not sign, build orders or open the wallet.
  func testTopupMetaMaskNoticeReadOnly() throws {
    let app = try openExistingWallet()
    let account = hotAccountBadges(in: app).firstMatch
    XCTAssertTrue(account.waitForExistence(timeout: 10)); account.tap()
    let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "充值", "USDC")).firstMatch
    XCTAssertTrue(entry.waitForExistence(timeout: 10)); entry.tap()
    XCTAssertTrue(app.staticTexts[" MetaMask 钱包支付"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["付款钱包"].exists)
    XCTAssertFalse(app.webViews.firstMatch.exists)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
  }

  /// 提案只读查看和下拉；前景空白没有可证明的读取回执，必须标记未覆盖。 / Proposals are read-only and drop-down; blanks in the foreground have no certificable reading receipts, and must be marked as not overwritten.
  func testCitizenProposalReadOnly() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch(); dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    let citizen = app.buttons.matching(NSPredicate(
      format: "label BEGINSWITH %@ AND label CONTAINS %@", "公民", "Tab ")).firstMatch
    XCTAssertTrue(citizen.waitForExistence(timeout: 10)); citizen.tap()
    let proposal = app.descendants(matching: .any).matching(NSPredicate(
      format: "label == %@", "提案")).firstMatch
    XCTAssertTrue(proposal.waitForExistence(timeout: 10)); proposal.tap()
    app.swipeDown()
    let failure = app.staticTexts.matching(NSPredicate(format:
      "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
      "提案链状态暂时不可用", "提案读取失败", "提案刷新失败")).firstMatch
    let card = app.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
      "投票中", "已通过", "已拒绝", "已执行", "执行失败")).firstMatch
    let observed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      failure.exists || card.exists
    }, object: nil)
    let terminal = XCTWaiter.wait(for: [observed], timeout: 30) == .completed
    XCTAssertFalse(failure.exists, "提案真实读取失败，不能以空白页面判成功")
    if failure.exists { return }
    guard terminal && card.exists else {
      throw XCTSkip("提案前景无卡片/成功回执，仅完成进入及下拉，实网读取未覆盖")
    }
    XCTAssertTrue(card.isHittable, "未观察到实际提案卡片")
    NSLog("PROPOSAL_UI readonly_card=1")
  }

  /// 只读展开原宪法章、节并读到条文；不点击修改、投票或任何链操作。 / Only read the chapters and sections of the original Constitution and read the provisions; do not click to modify, vote or any chain operation.
  func testCitizenConstitutionReadOnly() throws {
    let app = XCUIApplication(bundleIdentifier: targetBundleIdentifier)
    app.launch(); dismissPermissionGuideIfNeeded(in: app)
    try requireMainNavigation(in: app)
    let citizen = app.buttons.matching(NSPredicate(
      format: "label BEGINSWITH %@ AND label CONTAINS %@", "公民", "Tab ")).firstMatch
    XCTAssertTrue(citizen.waitForExistence(timeout: 10)); citizen.tap()
    let legislation = app.descendants(matching: .any).matching(NSPredicate(
      format: "label == %@", "立法")).firstMatch
    XCTAssertTrue(legislation.waitForExistence(timeout: 10)); legislation.tap()
    let constitution = app.descendants(matching: .any).matching(NSPredicate(
      format: "label CONTAINS %@", "《公民宪法》")).firstMatch
    XCTAssertTrue(constitution.waitForExistence(timeout: 20)); constitution.tap()
    let chapter = app.buttons["展开本章"].firstMatch
    XCTAssertTrue(chapter.waitForExistence(timeout: 30), "未读到原宪法章结构")
    chapter.tap()
    let section = app.buttons["展开本节"].firstMatch
    XCTAssertTrue(section.waitForExistence(timeout: 10))
    let before = Set(app.staticTexts.allElementsBoundByIndex.flatMap {
      $0.label.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    })
    section.tap()
    let immutable = app.staticTexts.matching(NSPredicate(
      format: "label MATCHES %@", ReadOnlySurface.immutableLabelPattern)).firstMatch
    // 仅在当前阅读器有界滚动；不依赖金额/用户内容、不新增生产语义或截图。 / Only scroll with boundaries in the current reader; do not rely on the amount/user content, do not add production semantics or screenshots.
    var sawImmutable = false
    var sawContent = false
    for attempt in 0...3 {
      if immutable.waitForExistence(timeout: attempt == 0 ? 10 : 2) && immutable.isHittable {
        sawImmutable = true
      }
      if ReadOnlySurface.articleContent(before: before,
        after: app.staticTexts.allElementsBoundByIndex.map { $0.label }).count >= 2 {
        sawContent = true
      }
      if sawImmutable && sawContent { break }
      if attempt < 3 { app.swipeUp() }
    }
    XCTAssertTrue(sawImmutable, "展开后未读到真实条文标记")
    // 有标题时页面不显示“第N条”；只核对本节展开后新增的非空标题及正文/款文字。 / When there is a title, the page does not display "Article N"; only check the non-empty title and body/text added after the expansion of this section.
    // Flutter合并语义按行拆解，旧页元数据或仅有不可修改徽标不能让此断言通过。 / Flutter merge semantics are disassembled by line, and old page metadata or only non-modifiable logos cannot allow this assertions to pass.
    XCTAssertTrue(sawContent, "本节未显示非空条文标题及正文/款文字")
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(
      format: "label CONTAINS %@", "法律读取失败")).firstMatch.exists)
    NSLog("CONSTITUTION_UI chapter=1 section=1 article=1")
  }

  private func requireMainNavigation(in app: XCUIApplication) throws {
    if walletGateCreate(in: app).waitForExistence(timeout: 2) {
      throw XCTSkip("正常App尚无账户；模拟器须先导入公开冷账户，真机账户由用户准备")
    }
    XCTAssertTrue(
      chatTab(in: app).waitForExistence(timeout: 20),
      "CitizenApp既未显示钱包门禁，也未进入五主导航"
    )
  }

  /// 首次启动的权限说明不属于创作者流程；黑盒验收只选择稍后授权， / The permission description of the first start does not belong to the creator process; the black box acceptance only chooses to authorize later,
  /// 避免触发系统弹窗，也不更改正式 App 的会员、钱包或身份数据。 / Avoid triggering system pop-up windows, and do not change the membership, wallet or identity data of the official App.
  private func dismissPermissionGuideIfNeeded(in app: XCUIApplication) {
    // 已进入钱包页时不再等待不存在的权限说明，避免平台为超时请求整个语义树。 / When you have entered the wallet page, you will no longer wait for the permission description that does not exist to avoid the platform requesting the entire semantic tree for timeout.
    if walletGateCreate(in: app).exists { return }
    let later = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "稍后再说")
    ).firstMatch
    if later.waitForExistence(timeout: 2) {
      later.tap()
      return
    }
    // Flutter 在部分 iOS 版本的首个 semantics frame 不会立即暴露按钮； / Flutter will not immediately expose the button in the first semantics frame of some iOS versions;
    // 只有主导航仍不存在时，才点击权限说明页固定的「稍后再说」位置。 / Only when the main navigation still does not exist, click the fixed "Later" position on the permission description page.
    if !chatTab(in: app).exists {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.91)).tap()
    }
  }

  /// Flutter 的 NavigationDestination 在 iOS 会把“第几个 Tab”等系统语义合并进 label， / Flutter's NavigationDestination will merge system semantics such as "how many Tabs" into label in iOS.
  /// 因此必须按按钮标签包含“聊天”定位，不能假定辅助功能标签精确等于可见文案。 / Therefore, the button label must contain the "chat" positioning, and it cannot be assumed that the accessibility label is exactly equal to the visible copy.
  private func chatTab(in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "聊天")
    ).firstMatch
  }
}
#endif
