// 验证原有流程、安全、媒体及性能，保持原六个测试类与生命周期。 / Verify the original process, security, media and performance, and maintain the original six test classes and lifecycle.

package com.crcfrcn.citizenapp

import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Debug
import android.os.SystemClock
import android.security.NetworkSecurityPolicy
import android.system.Os
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.lang.reflect.InvocationTargetException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject
import org.citizen.sdk.CitizenExternalSignerTransport
import org.citizen.sdk.CitizenSignature
import org.citizen.sdk.CitizenSigningOutcome
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

// 在Android设备验证广场媒体通道、规格及安全文件操作。 / Verify the media channel, specifications and security file operation in the square on the Android device.



/** 广场媒体原生契约的 Android 设备级测试；不读写相册、账户或远端存储。 / Android device-level test of Square Media Native Contract; do not read or write albums, accounts or remote storage. */
@RunWith(AndroidJUnit4::class)
@UnstableApi
class SquareMediaChannelInstrumentedTest {
    @Test
    fun rangeSourceBoundsEveryReadAndStopsAfterClose() {
        val calls = mutableListOf<Pair<Long,Int>>()
        val source = SquareRangeSource(600000) { offset, size ->
            calls.add(offset to size)
            ByteArray(size) { ((offset+it)%251).toByte() }
        }
        assertEquals(600000L, source.open(DataSpec.Builder().setUri(Uri.parse("citizenmedia://player/1")).build()))
        val buffer = ByteArray(65536)
        var total = 0
        while (true) {
            val count = source.read(buffer,0,buffer.size)
            if (count == -1) break
            for (i in 0 until count) assertEquals(((total+i)%251).toByte(),buffer[i])
            total += count
        }
        assertEquals(600000,total)
        assertEquals(listOf(0L to 524288,524288L to 75712),calls)
        source.close()
        assertThrows(IOException::class.java) { source.read(buffer,0,1) }
        assertEquals(2,calls.size)
    }

    @Test
    fun rangeSourceRejectsShortBlocksAndHonorsSeek() {
        val source = SquareRangeSource(100) { offset,size ->
            assertEquals(20L,offset); assertEquals(10,size); ByteArray(9)
        }
        assertEquals(10L,source.open(DataSpec.Builder().setUri(Uri.parse("citizenmedia://player/1")).setPosition(20).setLength(10).build()))
        assertThrows(IOException::class.java) { source.read(ByteArray(10),0,10) }
        source.close()
    }

    @Test
    fun requestAcceptsOnlyThePublishedCodecEnvelope() {
        val request = SquareVideoRequest.from(MethodCall("transcode_video", validArguments()))
        assertEquals(854, request.videoWidth)
        assertEquals(48_000, request.audioSampleRate)
        assertEquals(2, request.keyframeSecs)
        assertEquals(12L * 1024 * 1024, request.videoMaxBytes)
        assertEquals(120 * 1024, request.coverBytes)

        val boundary = validArguments().toMutableMap().apply { this["video_max_bytes"] = 3L * 1024 * 1024 * 1024 }
        assertEquals(3L * 1024 * 1024 * 1024, SquareVideoRequest.from(MethodCall("transcode_video", boundary)).videoMaxBytes)
        boundary["video_max_bytes"] = 3L * 1024 * 1024 * 1024 + 1
        assertThrows(IllegalArgumentException::class.java) {
            SquareVideoRequest.from(MethodCall("transcode_video", boundary))
        }

        val invalid = validArguments().toMutableMap().apply { this["audio_sample_rate"] = 44_100 }
        assertThrows(IllegalArgumentException::class.java) {
            SquareVideoRequest.from(MethodCall("transcode_video", invalid))
        }
    }

    @Test
    fun capabilitiesAlwaysReportBothFailClosedFlags() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val capabilities = SquareVideoTranscoder(context).capabilities()
        assertEquals(setOf("can_encode_hevc", "can_decode_hevc"), capabilities.keys)
        assertEquals(2, capabilities.values.size)
    }

    @Test
    fun fastStartMovesMoovAndPatchesChunkOffset() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val file = File(context.cacheDir, "square-faststart-test.mp4")
        file.delete()
        val ftyp = atom("ftyp", byteArrayOf())
        val mdat = atom("mdat", byteArrayOf(1, 2, 3, 4))
        val oldChunkOffset = ftyp.size + 8
        val stcoPayload = ByteBuffer.allocate(12).order(ByteOrder.BIG_ENDIAN)
            .putInt(0)
            .putInt(1)
            .putInt(oldChunkOffset)
            .array()
        val stbl = atom("stbl", atom("stco", stcoPayload))
        val minf = atom("minf", stbl)
        val mdia = atom("mdia", minf)
        val trak = atom("trak", mdia)
        val moov = atom("moov", trak)
        file.writeBytes(ftyp + mdat + moov)
        assertFalse(SquareMp4FastStart.isFastStart(file))

        SquareMp4FastStart.optimize(file)

        assertTrue(SquareMp4FastStart.isFastStart(file))
        val bytes = file.readBytes()
        val stcoIndex = bytes.indexOfSlice("stco".toByteArray())
        val patchedOffset = ByteBuffer.wrap(bytes, stcoIndex + 12, 4)
            .order(ByteOrder.BIG_ENDIAN)
            .int
        assertEquals(oldChunkOffset + moov.size, patchedOffset)
        file.delete()
    }

    private fun validArguments(): Map<String, Any> = mapOf(
        "input_path" to "/tmp/input.mov",
        "output_path" to "/tmp/output.mp4",
        "cover_path" to "/tmp/cover.png",
        "video_width" to 854,
        "video_height" to 480,
        "video_bitrate" to 386_000,
        "video_peak_bitrate" to 675_000,
        "audio_bitrate" to 64_000,
        "audio_sample_rate" to 48_000,
        "video_frame_rate" to 30,
        "keyframe_secs" to 2,
        "video_max_seconds" to 180,
        "video_max_bytes" to 12L * 1024 * 1024,
        "cover_dimension" to 540,
        "cover_quality" to 70,
        "cover_bytes" to 120 * 1024,
    )

    private fun atom(type: String, payload: ByteArray): ByteArray = ByteArrayOutputStream().use { output ->
        output.write(ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(payload.size + 8).array())
        output.write(type.toByteArray())
        output.write(payload)
        output.toByteArray()
    }

    private fun ByteArray.indexOfSlice(needle: ByteArray): Int {
        for (index in 0..size - needle.size) {
            if (needle.indices.all { this[index + it] == needle[it] }) return index
        }
        error("未找到目标字节序列")
    }
}

// 验证已安装App启动、钱包选择、扫码返回及聊天恢复的设备流程。 / Verify the device process of installed App start-up, wallet selection, scan code return and chat recovery.



/** 只操作已有隔离账户的页面；不输入账户、金额、身份凭据，不发送或提交。 / Only operate the page with the quarantined account; do not enter the account, amount, identity credentials, do not send or submit. */
@RunWith(AndroidJUnit4::class)
class AppFlowInstrumentedTest {
    @Test fun chatNotificationOpenKeepsOnlyKnownWake() {
        val id = UUID.randomUUID().toString().replace("-", "").repeat(2)
        val intent = ChatNotificationService.openIntent(context, id)
        assertNull(ChatNotificationService.openedPayload(context, intent))
        val receipts = context.getSharedPreferences("chat_notifications", Context.MODE_PRIVATE)
        try {
            receipts.edit().putLong(id, System.currentTimeMillis()).commit()
            intent.putExtra("unrelated", "ignored")
            assertEquals(mapOf("event" to "chat_wake", "notice_id" to id),
                ChatNotificationService.openedPayload(context, intent))
            assertNull(ChatNotificationService.openedPayload(context, intent.putExtra("notice_id", "wrong")))
        } finally {
            receipts.edit().remove(id).commit()
        }
    }

    @Test fun signingOutcomeMatchesSharedContract() {
        val vectors = InstrumentationRegistry.getInstrumentation().context.assets
            .open("signing_outcome.json").bufferedReader().use { JSONArray(it.readText()) }

        fun bytes(spec: JSONObject): ByteArray =
            ByteArray(spec.getInt("length")) { spec.getInt("byte").toByte() }

        assertEquals(3, vectors.length())
        for (index in 0 until vectors.length()) {
            val fields = vectors.getJSONObject(index).getJSONObject("fields")
            val account = bytes(fields.getJSONObject("accountId"))
            val hash = bytes(fields.getJSONObject("payloadHash"))
            val outcome = if (fields.has("signature")) {
                CitizenSigningOutcome.Completed(account, hash, CitizenSignature(bytes(fields.getJSONObject("signature"))))
            } else {
                CitizenSigningOutcome.ExternalPending(
                    account, hash, CitizenExternalSignerTransport.QR_V1,
                    fields.getString("expiresAt"), fields.getString("sessionId"), fields.getString("transportRequest"),
                )
            }
            val output = SigningOutcomeMessage.encode(outcome)
            assertEquals(fields.keys().asSequence().toSet(), output.keys)
            for (key in output.keys) {
                val expected = fields.get(key)
                if (expected is JSONObject) {
                    assertArrayEquals(key, bytes(expected), output[key] as ByteArray)
                } else {
                    assertEquals(key, expected, output[key])
                }
            }
        }
    }

    @Test fun startupGateSurvivesRelaunch() {
        val activity = launch()
        val gate = ready()
        val pid = android.os.Process.myPid()
        instrumentation.runOnMainSync { activity.recreate() }
        await { activity.isDestroyed }
        assertEquals("Activity 重建不得更换进程", pid, android.os.Process.myPid())
        assertEquals("Activity 重建后启动门禁不一致", gate, ready())
    }

    @Test fun sdkHandoffWaitsForRequestsAndStopsOnCloseFailure() {
        val slot = SdkInstance<Any>()
        val first = slot.open("wallet") { Any() }
        assertSame(first, slot.open("wallet") { error("重建必须接回原实例") })
        slot.beginClose(first)
        assertSame(first, slot.closing())
        assertTrue(runCatching { slot.open("wallet") { error("释放前不得创建") } }.isFailure)
        assertSame(first, slot.closing())
        slot.released(first)
        val second = Any()
        assertSame(second, slot.open("wallet") { second })
        assertTrue(first !== second)

        val queue = SdkSessionHandoff.Queue()
        val old = queue.attach()
        val inFlight = old.accept()!!
        val nativeClose = CompletableFuture<Void>()
        var closeStarted = false
        val closed = old.close { closeStarted = true; nativeClose }
        val next = queue.attach()
        val opening = next.beforeOpen()
        assertNull(old.accept())
        assertFalse(closeStarted)
        assertFalse(opening.isDone)

        inFlight.complete(null)
        assertTrue(closeStarted)
        assertFalse(opening.isDone)
        nativeClose.complete(null)
        closed.join()
        opening.join()

        val failure = IllegalStateException("fixture close failure")
        next.close { CompletableFuture<Void>().apply { completeExceptionally(failure) } }
        val skipped = queue.attach()
        val skippedClose = skipped.close { error("会话未打开时不得尝试关闭") }
        assertTrue(skippedClose.isCompletedExceptionally)
        val later = queue.attach().beforeOpen()
        assertSame(failure, later.handle { _, error -> error.cause ?: error }.join())
    }

    @Test fun tradeWalletSelectionReturnsToEmptyForm() {
        main()
        tab("交易")
        for (index in listOf(0,1,0)) {
            tap("选择交易钱包")
            val rows = hotRows()
            assumeTrue("须预置两个可见热账户；不自动建账户", rows.size >= 2)
            val selectedIndex = accountIndex(rows[index])!!
            click(rows[index])
            emptyTrade()
            await { nodes().any { labels(it).any { text ->
                text.split(", ", "\n").any { part -> part.trim() == "当前付款账户：#$selectedIndex" }
            } } }
        }
    }

    @Test fun scannerReturnsToEmptyForm() {
        main(); tab("交易"); tap("扫码填入收款地址")
        // 不自动授予系统相机权限；隔离设备须预先完成权限设置。 / The system camera permission is not automatically granted; the isolation device must complete the permission setting in advance.
        assumeTrue("须预置相机权限", nodes().any { it.packageName?.toString() == packageName })
        back(); emptyTrade()
    }

    @Test fun creatorEntryDisplaysImmediately() {
        main(); creator()
    }

    @Test fun chatResumesWithoutSending() {
        main(); tab("聊天"); chatReady()
        instrumentation.sendKeyDownUpSync(KeyEvent.KEYCODE_HOME)
        val intent = context.packageManager.getLaunchIntentForPackage(packageName)!!
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
        await { node("聊天") != null }; chatReady()
    }

    companion object {
        internal val instrumentation get() = InstrumentationRegistry.getInstrumentation()
        internal val context get() = instrumentation.targetContext
        internal const val packageName = "com.crcfrcn.citizenapp"
        internal fun launch(): android.app.Activity {
            assertEquals(packageName, context.packageName)
            assertEquals("必须使用Release目标", 0, context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE)
            val intent = context.packageManager.getLaunchIntentForPackage(packageName)!!
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            return instrumentation.startActivitySync(intent)
        }
        internal fun nodes(): List<AccessibilityNodeInfo> {
            val result = mutableListOf<AccessibilityNodeInfo>()
            val root = instrumentation.uiAutomation.rootInActiveWindow
            val window = Rect(); root?.getBoundsInScreen(window)
            fun visit(node: AccessibilityNodeInfo?) {
                if (node == null) return
                val bounds = Rect(); node.getBoundsInScreen(bounds)
                if (node.packageName?.toString() == packageName && node.isVisibleToUser && Rect.intersects(window,bounds)) result.add(node)
                for (i in 0 until node.childCount) visit(node.getChild(i))
            }
            visit(root)
            return result
        }
        // Flutter官方桥对普通控件写contentDescription，对输入框写text/hintText；Tab提示用逗号合并。 / The official bridge of Flutter writes contentDescription for ordinary controls and text/hintText for the input box; Tab prompts to merge with commas.
        internal fun labels(node: AccessibilityNodeInfo): List<String> = listOfNotNull(
            node.text,node.contentDescription,
            if (Build.VERSION.SDK_INT >= 28) node.hintText else null,
            if (Build.VERSION.SDK_INT >= 28) node.tooltipText else null,
        ).map { it.toString() }
        internal fun node(label: String) = nodes().firstOrNull { item ->
            labels(item).any { it.split(", ", "\n").any { part -> part.trim() == label } }
        }
        internal fun accountIndex(node: AccessibilityNodeInfo): Int? = labels(node).firstNotNullOfOrNull {
            Regex("(?s)^#([0-9]+)(?:[\\s,].*)?$").matchEntire(it)?.groupValues?.get(1)?.toIntOrNull()
        }
        internal fun hotRows() = nodes().filter { accountIndex(it) != null }.distinctBy { accountIndex(it) }
        internal fun await(timeout: Long = 10000, predicate: () -> Boolean) {
            val end = SystemClock.elapsedRealtime() + timeout
            while (true) {
                val ready = predicate()
                assertTrue("等待指定页面超时", SystemClock.elapsedRealtime() <= end)
                if (ready) return
                SystemClock.sleep(50) // 即使条件迟到才成立，也必须核对截止时间。 / Even if the conditions are late, the deadline must be checked.
            }
        }
        internal fun click(node: AccessibilityNodeInfo) {
            var target: AccessibilityNodeInfo? = node
            while (target != null && !target.isClickable) target = target.parent
            assertTrue("页面控件不可点击", target?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true)
        }
        internal fun tap(label: String) { await { node(label) != null }; click(node(label)!!) }
        internal fun tab(label: String) { tap(label) }
        internal fun back() { instrumentation.sendKeyDownUpSync(KeyEvent.KEYCODE_BACK) }
        internal fun ready(): Boolean {
            await(30000) { node("创建钱包") != null || node("聊天") != null || node("稍后再说") != null }
            node("稍后再说")?.let { click(it) }
            await(30000) { node("创建钱包") != null || node("聊天") != null }
            return node("创建钱包") != null
        }
        internal fun main() { launch(); assumeTrue("须预置已解锁隔离账户", !ready()) }
        internal fun emptyTrade() {
            await { node("扫码填入收款地址") != null && node("选择交易钱包") != null && nodes().count { it.isEditable } >= 2 }
            val fields = nodes().filter { it.isEditable }
            assertTrue("返回后表单必须保持全部空值", fields.all { it.text.isNullOrEmpty() })
        }
        internal fun creator() {
            tab("我的"); await { node("我的用户码") != null }; await { node("创作者") != null }
            val started = SystemClock.elapsedRealtime()
            click(node("创作者")!!)
            await(1000) { nodes().any { n -> listOf(n.text,n.contentDescription).any { t -> t?.contains("我的创作者会员") == true } } }
            assertTrue("点击至创作者内容就绪须在1秒内", SystemClock.elapsedRealtime() - started <= 1000)
        }
        internal fun chatReady() {
            await(30000) { node("新建") != null }
            await(30000) { node("正在读取本地会话") == null }
            assertNull(node("聊天暂时无法使用，请稍后重试"))
            assertNull(node("验证并准备聊天与通讯录密钥"))
        }
        internal fun scroll() {
            val scroll = nodes().firstOrNull { it.isScrollable }
            assertTrue("真实列表不可滚动", scroll?.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) == true)
            instrumentation.waitForIdleSync()
        }
    }
}

// 验证聊天保护目录、MLS传输及注册记录的安全边界。 / Verify the security boundaries of chat protection directory, MLS transmission and registration records.



// 在Android设备验证聊天保护目录及存储路径边界。 / Verify the chat protection directory and storage path boundary on Android devices.



/** 使用生产保护函数；目录只属于本用例。 / Use the production protection function; the directory only belongs to this use case. */
@RunWith(AndroidJUnit4::class)
class ChatStorageInstrumentedTest {

    // 只调用生产纯处理函数，不启动Activity、选择器、钱包或网络。 / Only call the production pure processing function, do not start Activity, selector, wallet or network.
    private fun mediaString(methodName: String, value: String?): String {
        val method = ChatMediaChannel::class.java.getDeclaredMethod(methodName, String::class.java)
        method.isAccessible = true
        return method.invoke(null, value) as String
    }

    @Test fun mediaFileNamePreservesAsciiAndUnicodeBoundaries() {
        val samples = listOf(
            null to "attachment", "" to "attachment", " \t\n" to "attachment",
            "\t name.pdf\n" to "name.pdf", "a/b\\c.PDF" to "a_b_c.PDF",
            "a\u0000b\u007f.txt" to "ab.txt", ".hidden" to ".hidden",
            "\u00a0name.txt\u00a0" to "\u00a0name.txt\u00a0",
            "\u2003name.txt\u2003" to "\u2003name.txt\u2003"
        )
        for ((input, expected) in samples) assertEquals(expected, mediaString("safeFileName", input))
    }

    @Test fun mediaFileNameUsesUtf8ByteLimit() {
        val samples = listOf(
            "a".repeat(251) + ".txt" to "a".repeat(251) + ".txt",
            "a".repeat(252) + ".txt" to "attachment.txt",
            "中".repeat(83) + ".txt" to "中".repeat(83) + ".txt",
            "中".repeat(84) + ".txt" to "attachment.txt",
            "😀".repeat(62) + ".txt" to "😀".repeat(62) + ".txt",
            "😀".repeat(63) + ".txt" to "attachment.txt"
        )
        for ((input, expected) in samples) assertEquals(expected, mediaString("safeFileName", input))
    }

    @Test fun mediaExtensionRejectsInvalidAndLongSuffixes() {
        val samples = listOf("name.PDF" to ".pdf", "name" to "", ".hidden" to "",
            "name." to "", "a.b-c" to "", "name.中文" to "",
            "name." + "z".repeat(16) to "." + "z".repeat(16),
            "name." + "z".repeat(17) to "")
        for ((input, expected) in samples) assertEquals(expected, mediaString("extension", input))
    }

    @Test fun chatDirectoryProtectionPreservesBytesAndPermissions() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "chat-protection-${UUID.randomUUID()}").canonicalFile.apply { mkdirs() }
        try {
            val bytes = byteArrayOf(0, 1, 2, 127, -1)
            val database = File(root, "chat.isar").apply { writeBytes(bytes) }
            ChatStorageChannel.protectOwnedTree(root)
            assertArrayEquals(bytes, database.readBytes())
            assertEquals(0b111000000, Os.stat(root.path).st_mode and 0b111111111)
            assertEquals(0b110000000, Os.stat(database.path).st_mode and 0b111111111)
        } finally { root.deleteRecursively() }
    }

    @Test fun chatDirectoryProtectionRejectsLinks() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "chat-protection-${UUID.randomUUID()}").canonicalFile.apply { mkdirs() }
        try {
            val data = File(root, "chat_data").apply { mkdir() }
            val outside = File(root, "outside").apply { writeText("unchanged") }
            val link = File(data, "link")
            Os.symlink(outside.path, link.path)
            assertThrows(IOException::class.java) { ChatStorageChannel.protectOwnedTree(data) }
            assertEquals("unchanged", outside.readText())
            assertTrue(link.delete())
        } finally { root.deleteRecursively() }
    }
}

// 验证Android应用对公网及本地明文网络的系统拒绝。 / Verify the system rejection of the Android application to the public network and the local plaintext network.



/** 验证MLS认证与聊天所依赖的系统传输边界；不访问网络、钱包或设备存储。 / Verify the system transmission boundary relied on by MLS authentication and chat; do not access the network, wallet or device storage. */
@RunWith(AndroidJUnit4::class)
class MlsTransportSecurityInstrumentedTest {
    @Test
    fun applicationPolicyRejectsCleartextForPublicAndLocalHosts() {
        val policy = NetworkSecurityPolicy.getInstance()
        assertFalse(policy.isCleartextTrafficPermitted)
        for (host in listOf("www.crcfrcn.com", "localhost", "127.0.0.1")) {
            assertFalse(host, policy.isCleartextTrafficPermitted(host))
        }
    }
}

// 以独占设备目录验证原生注册记录保护和CAS，不启动钱包或网络。 / Verify the native registration record protection and CAS with the exclusive device directory, and do not start the wallet or network.



/** 使用生产原生CAS，测试根严格隔离，绝不读写用户的正式registration记录。 / Use the native CAS for production, strictly isolate the test root, and never read or write the user's official registration records. */
@RunWith(AndroidJUnit4::class)
class RegistrationRecordSecurityInstrumentedTest {
    @Test fun sdkPublicResourcesAndPurposeStayOwnedBySdk() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "sdk-contract-" + UUID.randomUUID()).also { check(it.mkdirs()) }
        val sdk = org.citizen.sdk.CitizenSdk.open(context, modules = org.citizen.sdk.CitizenSdkModules.QR, storageRoot = root)
        try {
            assertTrue(org.citizen.sdk.CitizenSdk.defaultAccountDerivation.value in 1..2)
            assertEquals(10, sdk.getCapabilities().statuses.size)
            val account = ByteArray(32) { 7 }
            val text = sdk.qrEncodeAccountId(account)
            val parsed = sdk.parseForPurpose(text, org.citizen.sdk.CitizenQrScanPurpose.COLD_ACCOUNT_IMPORT)
            assertEquals(5, parsed.document.kind)
            assertArrayEquals(account, text.let { (sdk.qrParse(it).content as org.citizen.sdk.CitizenQrDocument.Content.AccountId).accountId.let { hex -> hex.removePrefix("0x").chunked(2).map { it.toInt(16).toByte() }.toByteArray() } })
            val encoder = sdk.qrEncoder(text)
            val frame = encoder.next()
            assertTrue(frame.text.isNotEmpty())
            encoder.close(); encoder.close()
            try { encoder.next(); fail("closed QR transport accepted work") } catch (_: IllegalStateException) { }
            try { sdk.parseForPurpose("invalid", org.citizen.sdk.CitizenQrScanPurpose.COLD_ACCOUNT_IMPORT); fail("invalid QR accepted") } catch (_: org.citizen.sdk.CitizenSdkException) { }
        } finally { sdk.close(); check(root.deleteRecursively()) }
    }

    @Test fun nativeRecordWhitelistSeparatesMainAndAuxiliaryFiles() {
        assertTrue(isCitizenProtectedRecordName("registration.json"))
        assertFalse(isCitizenProtectedRecordName("unknown.json"))
        for (name in listOf("registration.json.lock", "registration.json.part")) {
            assertTrue(isCitizenProtectedRecordName(name, auxiliary = true))
            assertFalse(isCitizenProtectedRecordName(name))
        }
        for (name in listOf("registration.json/../identity.json", "../registration.json", "unknown.json")) {
            assertFalse(isCitizenProtectedRecordName(name, auxiliary = true))
        }
    }

    @Test fun productionCasRejectsStaleWritesLinksAndTraversal() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val isolated = File(context.filesDir, "app8_registration_test_" + UUID.randomUUID()).canonicalFile
        check(isolated.mkdirs())
        try {
            assertEquals(0, context.applicationInfo.flags and ApplicationInfo.FLAG_ALLOW_BACKUP)
            instrumentation.runOnMainSync {
                val activity = MainActivity()
                // 不启动Flutter、钱包或网络；仅把生产存储通道绑定到本测试独占的凭据加密根。 / Do not start Flutter, wallet or network; only bind the production storage channel to the credentials encryption root exclusive to this test.
                val base = object : ContextWrapper(context) {
                    override fun getFilesDir(): File = isolated
                }
                ContextWrapper::class.java.getDeclaredMethod("attachBaseContext", Context::class.java).apply {
                    isAccessible = true
                }.invoke(activity, base)
                val compare = MainActivity::class.java.getDeclaredMethod("compareProtectedRecord", MethodCall::class.java).apply {
                    isAccessible = true
                }
                fun cas(name: String, expected: String?, next: String): Boolean =
                    compare.invoke(activity, MethodCall("compareRecords", mapOf("name" to name, "expected" to expected, "next" to next))) as Boolean
                fun rejected(block: () -> Unit) {
                    try { block(); fail("必须拒绝越界或链接") }
                    catch (error: InvocationTargetException) { assertTrue(error.cause is Exception) }
                }
                val first = "{\"context\":\"chain-execution-checkpoint\"}"
                assertTrue(cas("registration.json", null, first))
                assertFalse(cas("registration.json", null, "{}"))
                val root = File(isolated, "citizenapp_records")
                val record = File(root, "registration.json")
                assertEquals(first, record.readText())
                assertEquals(384, Os.stat(record.path).st_mode and 511)
                assertEquals(448, Os.stat(root.path).st_mode and 511)
                assertFalse(File(root, "registration.json.part").exists())
                rejected { cas("../registration.json", null, "{}") }
                rejected { cas("unknown.json", null, "{}") }
                check(record.delete())
                val outside = File(isolated, "outside").apply { writeText("unchanged") }
                Os.symlink(outside.path, record.path)
                rejected { cas("registration.json", null, "{}") }
                assertEquals("unchanged", outside.readText())
                check(record.delete())
                assertTrue(cas("registration.json", null, "{}"))
                check(record.delete())
                assertFalse(record.exists())
            }
        } finally { check(isolated.deleteRecursively()) }
    }
}

// 测量设备启动、创作者入口、钱包滚动和视频转码性能。 / Measure device startup, creator entrance, wallet scrolling and video transcoding performance.



/** 记录真实Release进程耗时与PSS；采样次数不是性能阈值，缺固定设备基线不能判达标。 / Record the real Release process time consumption and PSS; the number of samples is not the performance threshold, and the lack of fixed device baseline cannot be judged to meet the standard. */
@RunWith(AndroidJUnit4::class)
class PerformanceInstrumentedTest {
    @Test fun launch() = sample("launch", before = {}, action = {
        AppFlowInstrumentedTest.launch(); AppFlowInstrumentedTest.ready()
    })

    @Test fun creatorEntry() = sample("creatorEntry", before = { AppFlowInstrumentedTest.main() }, action = {
        AppFlowInstrumentedTest.creator()
    })

    @Test fun walletScroll() {
        AppFlowInstrumentedTest.main(); AppFlowInstrumentedTest.tab("我的"); AppFlowInstrumentedTest.tap("钱包")
        val indices = mutableSetOf<Int>()
        repeat(12) {
            indices.addAll(AppFlowInstrumentedTest.nodes().mapNotNull { AppFlowInstrumentedTest.accountIndex(it) })
            val scroll = AppFlowInstrumentedTest.nodes().firstOrNull { it.isScrollable }
            scroll?.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            AppFlowInstrumentedTest.instrumentation.waitForIdleSync()
        }
        assumeTrue("须预置至少20个已有账户的长列表", indices.size >= 20)
        sample("walletScroll", before = {
            AppFlowInstrumentedTest.main(); AppFlowInstrumentedTest.tab("我的"); AppFlowInstrumentedTest.tap("钱包")
        }, action = { AppFlowInstrumentedTest.scroll() })
    }

    @Test fun mediaTranscode() {
        val context = AppFlowInstrumentedTest.context
        val name = InstrumentationRegistry.getArguments().getString("media_fixture") ?: ""
        assumeTrue("须提供隔离缓存内的合成视频夹具", name.matches(Regex("[A-Za-z0-9_-]+\\.mp4")))
        val input = File(context.cacheDir, name)
        assumeTrue("夹具必须为本应用缓存内的普通视频", input.isFile && input.canonicalFile.parentFile == context.cacheDir.canonicalFile)
        val transcoder = SquareVideoTranscoder(context)
        assumeTrue("须具备真实HEVC硬件编解码能力", transcoder.capabilities().values.all { it })
        sample("mediaTranscode", before = {}, action = {
            val directory = File(context.cacheDir, UUID.randomUUID().toString()).apply { mkdir() }
            try {
                val output = File(directory,"output.mp4"); val cover = File(directory,"cover.jpg")
                val request = SquareVideoRequest.from(MethodCall("transcode_video", mapOf(
                    "input_path" to input.path,"output_path" to output.path,"cover_path" to cover.path,
                    "video_width" to 854,"video_height" to 480,"video_bitrate" to 386000,
                    "video_peak_bitrate" to 675000,"audio_bitrate" to 64000,"audio_sample_rate" to 48000,
                    "video_frame_rate" to 30,"keyframe_secs" to 2,"video_max_seconds" to 180,
                    "video_max_bytes" to 12 * 1024 * 1024,"cover_dimension" to 540,"cover_quality" to 70,"cover_bytes" to 120 * 1024)))
                val done = CountDownLatch(1); var passed = false
                AppFlowInstrumentedTest.instrumentation.runOnMainSync {
                    transcoder.transcode(request,object: MethodChannel.Result {
                        override fun success(result: Any?) { passed = result is Map<*,*>; done.countDown() }
                        override fun error(code: String,message: String?,details: Any?) { done.countDown() }
                        override fun notImplemented() { done.countDown() }
                    })
                }
                assertTrue("真实转码超时", done.await(180,TimeUnit.SECONDS))
                assertTrue("真实转码失败", passed && output.length() > 0 && cover.length() > 0)
            } finally { AppFlowInstrumentedTest.instrumentation.runOnMainSync { transcoder.cancel() }; directory.deleteRecursively() }
        })
    }

    private fun sample(name: String, before: () -> Unit, action: () -> Unit) {
        val samples = JSONArray()
        repeat(5) {
            before()
            val started = SystemClock.elapsedRealtimeNanos(); action()
            val elapsed = SystemClock.elapsedRealtimeNanos() - started
            val memory = Debug.MemoryInfo(); Debug.getMemoryInfo(memory)
            samples.put(JSONObject().put("elapsed_ns",elapsed).put("pss_kb",memory.totalPss))
        }
        val data = JSONObject().put("test",javaClass.name + "#" + name).put("samples",samples)
        AppFlowInstrumentedTest.instrumentation.sendStatus(2,Bundle().apply { putString("citizenapp_metrics",data.toString()) })
    }
}
