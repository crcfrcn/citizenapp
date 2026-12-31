// 承载Android应用并桥接推送、权限、受保护记录及钱包回跳和后台擦除。 / Carry Android applications and bridge push, permissions, protected records and wallet bounce and background erasure.

package com.crcfrcn.citizenapp

import org.citizen.sdk.*
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.ConcurrentHashMap
import java.lang.reflect.Modifier
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.Lifecycle
import io.flutter.view.TextureRegistry
import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.install.model.UpdateAvailability
import android.Manifest
import android.app.PendingIntent
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Canvas
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.ImageView
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import java.io.File

/** 聊天通知独立于 Activity；FlutterFire 收件回调继续承担邮箱唤醒和令牌更新。 */
class ChatNotificationService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        val started = android.os.SystemClock.elapsedRealtime()
        fun trace(phase: String, code: String) {
            val elapsed = android.os.SystemClock.elapsedRealtime() - started
            Log.i("CitizenChatPush", "side=android phase=$phase code=$code elapsed_ms=$elapsed")
        }
        trace("receive", "entered")
        val data = message.data
        val noticeId = data["notice_id"]
        if (noticeId == null || data.size != 2 || data["event"] != "chat_wake" || !noticePattern.matches(noticeId)) {
            trace("payload", "ignored")
            return
        }
        trace("payload", "accepted")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            trace("permission", "denied")
            return
        }

        ensureChannel(this)
        val notifications = NotificationManagerCompat.from(this)
        if (!notifications.areNotificationsEnabled()) {
            trace("permission", "notifications_disabled")
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            getSystemService(NotificationManager::class.java)
                ?.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
        ) {
            trace("channel", "disabled")
            return
        }

        val displayed = getSharedPreferences(RECEIPTS, Context.MODE_PRIVATE)
        if (displayed.contains(noticeId)) {
            trace("dedup", "already_displayed")
            return
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            openIntent(this, noticeId),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("公民")
            .setContentText("你有一条新消息")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pendingIntent)
            .build()
        try {
            notifications.notify(noticeId, 1, notification)
            trace("notify", "requested")
        } catch (_: SecurityException) {
            // 系统权限可能在检查后被用户关闭。
            trace("notify", "security_exception")
            return
        }
        val now = System.currentTimeMillis()
        val edited = displayed.edit().putLong(noticeId, now)
        val newest = displayed.all.entries
            .mapNotNull { (id, time) -> (time as? Long)?.let { id to it } }
            .sortedByDescending { it.second }
        for ((index, entry) in newest.withIndex()) {
            if (entry.second < now - RECEIPT_TTL || index >= MAX_RECEIPTS - 1) {
                edited.remove(entry.first)
            }
        }
        edited.apply()
    }

    companion object {
        private const val CHANNEL = "chat_messages"
        private const val RECEIPTS = "chat_notifications"
        private const val OPEN_ACTION = "com.crcfrcn.citizenapp.CHAT_WAKE"
        private const val RECEIPT_TTL = 7 * 24 * 60 * 60 * 1000L
        private const val MAX_RECEIPTS = 2048
        private val noticePattern = Regex("^[a-f0-9]{64}$")

        internal fun openIntent(context: Context, id: String) =
            Intent(context, MainActivity::class.java).apply {
                action = OPEN_ACTION
                data = Uri.Builder().scheme("citizenapp").authority("chat-wake").appendPath(id).build()
                putExtra("event", "chat_wake")
                putExtra("notice_id", id)
                flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }

        fun openedPayload(context: Context, intent: Intent): Map<String, String>? {
            if (intent.action != OPEN_ACTION || intent.getStringExtra("event") != "chat_wake") return null
            val id = intent.getStringExtra("notice_id") ?: return null
            if (!noticePattern.matches(id) || intent.data?.lastPathSegment != id) return null
            val seen = context.getSharedPreferences(RECEIPTS, Context.MODE_PRIVATE).getLong(id, 0)
            if (System.currentTimeMillis() - seen !in 0..RECEIPT_TTL) return null
            return mapOf("event" to "chat_wake", "notice_id" to id)
        }

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (manager.getNotificationChannel(CHANNEL) != null) return
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "聊天消息", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "收到新的端到端加密消息时通知"
                    enableVibration(true)
                },
            )
        }
    }
}

private class LaunchArtwork(context: Context, private val onFirstDraw: () -> Unit) : ImageView(context) {
    private var drawn = false

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (!drawn) {
            drawn = true
            post { if (isAttachedToWindow) onFirstDraw() }
        }
    }
}

// 清算行设备会话只使用 AndroidKeyStore 内不可导出的签名密钥。
private fun offbankDeviceKey(scope: String, existingOnly: Boolean): java.security.KeyStore.PrivateKeyEntry {
    require(scope.matches(Regex("[0-9a-f]{64}")))
    val alias = "citizenapp.offbank.$scope"
    val store = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    if (!store.containsAlias(alias)) {
        check(!existingOnly)
        java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore").apply {
            initialize(android.security.keystore.KeyGenParameterSpec.Builder(
                alias, android.security.keystore.KeyProperties.PURPOSE_SIGN
            ).setAlgorithmParameterSpec(java.security.spec.ECGenParameterSpec("secp256r1"))
                .setDigests(android.security.keystore.KeyProperties.DIGEST_SHA256).build())
            generateKeyPair()
        }
    }
    return store.getEntry(alias, null) as java.security.KeyStore.PrivateKeyEntry
}

class MainActivity : FlutterFragmentActivity() {
    private var sdkChannel: CitizenAppSdkChannel? = null
    private val securityChannelName = "citizenapp/security"
    private val updateChannelName = "citizenapp/update"
    private val permissionsChannelName = "citizenapp/permissions"
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var networkGeneration = 0
    private var chatMediaChannel: ChatMediaChannel? = null
    private var chatStorageChannel: ChatStorageChannel? = null
    private var chatOpenChannel: EventChannel? = null
    private var chatOpenSink: EventChannel.EventSink? = null
    private var pendingChatOpen: Map<String, String>? = null
    private var squareMediaChannel: SquareMediaChannel? = null
    private val notificationPermissionRequestCode = 170517
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private var launchArtwork: ImageView? = null
    private var launchChannel: MethodChannel? = null
    private var launchVisibleAt: Long? = null
    private var launchArtworkDrawn = false
    private var launchSystemExited = Build.VERSION.SDK_INT < Build.VERSION_CODES.S
    private var launchReady = false
    private var launchFlutterFrame = false
    private var launchExitScheduled = false
    private val launchWithoutSystemSplash = Runnable { onLaunchSystemExit() }
    private val launchExit = Runnable {
        val artwork = launchArtwork ?: return@Runnable
        (artwork.parent as? ViewGroup)?.removeView(artwork)
        launchArtwork = null
    }
    private val launchDisplayListener = object : FlutterUiDisplayListener {
        override fun onFlutterUiDisplayed() {
            launchFlutterFrame = true
            finishLaunchWhenReady()
        }

        override fun onFlutterUiNoLongerDisplayed() = Unit
    }
    companion object {
        // 与 Cloudflare Worker FCM payload 的 android.notification.channel_id 一致。 / Consistent with android.notification.channel_id of Cloudflare Worker FCM payload.
        private const val SQUARE_POST_CHANNEL_ID = "square_posts"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureChatOpen(intent)
        val artwork = LaunchArtwork(this) {
            launchArtworkDrawn = true
            if (!launchSystemExited) {
                // 没有系统启动层的重建不会收到退场回调。
                launchArtwork?.postDelayed(launchWithoutSystemSplash, 500)
            }
            markLaunchArtworkVisible()
        }.apply {
            setImageResource(R.drawable.launch_artwork)
            setBackgroundColor(Color.WHITE)
            scaleType = ImageView.ScaleType.FIT_CENTER
            isClickable = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        launchArtwork = artwork
        addContentView(artwork, ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        ))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { splash ->
                splash.remove()
                onLaunchSystemExit()
            }
        }
    }

    private fun onLaunchSystemExit() {
        launchArtwork?.removeCallbacks(launchWithoutSystemSplash)
        launchSystemExited = true
        markLaunchArtworkVisible()
    }

    private fun markLaunchArtworkVisible() {
        val artwork = launchArtwork ?: return
        if (!launchArtworkDrawn || !launchSystemExited || launchVisibleAt != null) return
        // 从没有系统遮挡的下一帧开始计时，不把白底退场算进两秒。
        artwork.postOnAnimation {
            if (launchArtwork === artwork && launchVisibleAt == null) {
                launchVisibleAt = SystemClock.uptimeMillis()
                finishLaunchWhenReady()
            }
        }
    }

    // 图实际绘制、业务首帧已提交以及最短显示时间三者就绪后直接切换。
    private fun finishLaunchWhenReady() {
        val artwork = launchArtwork ?: return
        val since = launchVisibleAt ?: return
        if (!launchReady || !launchFlutterFrame || launchExitScheduled) return
        launchExitScheduled = true
        artwork.postDelayed(launchExit, (since + 2_000 - SystemClock.uptimeMillis()).coerceAtLeast(0))
    }

    /**
     * 已运行时的钱包回跳只把原 Activity 拉回前台。付款响应仍由 WebView 中的 / When running, the wallet bounces back and only pulls the original Activity back to the foreground. The payment response is still in WebView
     * provider 经 Relay 收取，不把 citizenapp://topup 继续发送成 Flutter 路由。 / The provider is collected by Relay and does not continue to send citizenapp://topup as a Flutter route.
     */
    override fun onNewIntent(intent: Intent) {
        if (isTopupCallback(intent.data)) {
            setIntent(intent)
            return
        }
        super.onNewIntent(intent)
        captureChatOpen(intent)
    }

    private fun captureChatOpen(intent: Intent) {
        val payload = ChatNotificationService.openedPayload(this, intent) ?: return
        val sink = chatOpenSink
        if (sink == null) pendingChatOpen = payload else sink.success(payload)
    }

    private fun walletSessionKey(): javax.crypto.SecretKey {
        val store = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val alias = "citizenapp.metamask"
        val existing = store.getKey(alias, null)
        if (existing != null) return existing as javax.crypto.SecretKey
        return javax.crypto.KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
            init(android.security.keystore.KeyGenParameterSpec.Builder(alias,
                android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or android.security.keystore.KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
        }.generateKey()
    }

    private fun readWalletSession(key: String): String? {
        val encoded = getSharedPreferences("citizenapp.metamask", MODE_PRIVATE).getString(key, null) ?: return null
        val bytes = android.util.Base64.decode(encoded, android.util.Base64.NO_WRAP)
        require(bytes.size >= 28)
        val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(javax.crypto.Cipher.DECRYPT_MODE, walletSessionKey(), javax.crypto.spec.GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        cipher.updateAAD(key.toByteArray(Charsets.UTF_8))
        return String(cipher.doFinal(bytes.copyOfRange(12, bytes.size)), Charsets.UTF_8)
    }

    private fun writeWalletSession(key: String, value: String?) {
        val preferences = getSharedPreferences("citizenapp.metamask", MODE_PRIVATE).edit()
        if (value == null) {
            check(preferences.remove(key).commit())
            return
        }
        val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(javax.crypto.Cipher.ENCRYPT_MODE, walletSessionKey())
        cipher.updateAAD(key.toByteArray(Charsets.UTF_8))
        check(cipher.iv.size == 12)
        val encoded = android.util.Base64.encodeToString(cipher.iv + cipher.doFinal(value.toByteArray(Charsets.UTF_8)), android.util.Base64.NO_WRAP)
        check(preferences.putString(key, encoded).commit())
    }

    private fun isTopupCallback(uri: Uri?): Boolean =
        uri?.scheme.equals("citizenapp", ignoreCase = true) &&
            uri?.host.equals("topup", ignoreCase = true)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        launchFlutterFrame = flutterEngine.renderer.isDisplayingFlutterUi()
        flutterEngine.renderer.addIsDisplayingFlutterUiListener(launchDisplayListener)
        launchChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/launch").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "ready") {
                    launchReady = true
                    finishLaunchWhenReady()
                    result.success(null)
                } else result.notImplemented()
            }
        }
        chatMediaChannel = ChatMediaChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        chatStorageChannel = ChatStorageChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        chatOpenChannel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/chat_open").apply {
            setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    chatOpenSink = events
                    val pending = pendingChatOpen
                    pendingChatOpen = null
                    if (pending != null) events.success(pending)
                }

                override fun onCancel(arguments: Any?) {
                    chatOpenSink = null
                }
            })
        }
        // 钱包SDK仅保存授权会话；密文在应用私有区，AES密钥只留Android Keystore。 / The wallet SDK only saves the authorization session; the cryptic text is in the private area of the application, and the AES key is only left in Android Keystore.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/metamask")
            .setMethodCallHandler { call, result ->
                try {
                    if (call.method == "hold" || call.method == "release") {
                        val leaseId = requireNotNull(call.argument<String>("lease_id"))
                        require(Regex("^top_[0-9a-f]{32}$").matches(leaseId))
                        if (call.method == "hold") {
                            val duration = requireNotNull(call.argument<Int>("duration_ms"))
                            require(duration in 1 until TopupHandshakeService.MAX_MILLIS.toInt())
                            TopupHandshakeService.hold(applicationContext, leaseId, duration, result)
                        } else {
                            TopupHandshakeService.release(leaseId)
                            result.success(null)
                        }
                        return@setMethodCallHandler
                    }
                    val key = requireNotNull(call.argument<String>("key"))
                    require(Regex("^mwp/[A-Za-z0-9._:/-]{1,252}$").matches(key))
                    when (call.method) {
                        "read" -> result.success(readWalletSession(key))
                        "write" -> {
                            val value = call.argument<String>("value")
                            require(value == null || value.toByteArray(Charsets.UTF_8).size <= 16384)
                            writeWalletSession(key, value)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("wallet_storage", "钱包会话保存不可用", null)
                }
            }

        sdkChannel = CitizenAppSdkChannel(this, flutterEngine)

        // 只监听系统网络事件；没有周期探测或服务器请求。 / Only listen to system network events; no periodic detection or server request.
        val networkManager = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/network").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                val generation = ++networkGeneration
                networkCallback?.let { networkManager.unregisterNetworkCallback(it) }
                fun available(): Boolean = networkManager.getNetworkCapabilities(networkManager.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                fun emit() { runOnUiThread { if (networkGeneration == generation) events.success(available()) } }
                val callback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) { emit() }
                    override fun onLost(network: Network) { emit() }
                    override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) { emit() }
                }
                networkCallback = callback
                networkManager.registerDefaultNetworkCallback(callback)
                emit()
            }
            override fun onCancel(arguments: Any?) {
                networkGeneration++
                networkCallback?.let { networkManager.unregisterNetworkCallback(it) }; networkCallback = null
            }
        })
        ensureSquarePostNotificationChannel()
        ChatNotificationService.ensureChannel(this)

        squareMediaChannel = SquareMediaChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext,
            flutterEngine.platformViewsController.registry,
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, securityChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enableScreenshotProtection" -> {
                        window.setFlags(
                            WindowManager.LayoutParams.FLAG_SECURE,
                            WindowManager.LayoutParams.FLAG_SECURE
                        )
                        result.success(null)
                    }
                    "disableScreenshotProtection" -> {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(null)
                    }
                    "beginEmergencyWipe" -> {
                        // 先把任务移出最近使用界面，但不 finish Activity，保留 Flutter / Move the task out of the recently used interface first, but do not finish Activity and keep Flutter.
                        // 引擎继续清除密钥与数据；进程若被系统终止则由 pending 门闩恢复。 / The engine continues to clear the key and data; if the process is terminated by the system, it will be restored by the pending lat.
                        window.setFlags(
                            WindowManager.LayoutParams.FLAG_SECURE,
                            WindowManager.LayoutParams.FLAG_SECURE
                        )
                        moveTaskToBack(true)
                        result.success(null)
                    }
                    "finishEmergencyWipe" -> {
                        // 先回复 Dart，下一轮主线程消息再移除任务，避免通道响应被销毁截断。 / Reply to Dart first, and then remove the task in the next round of the main thread message to avoid the channel response being destroyed and truncated.
                        result.success(null)
                        window.decorView.post { finishAndRemoveTask() }
                    }
                    "offbankDeviceKey", "offbankDeviceSign" -> {
                        try {
                            val scope = call.argument<String>("scope") ?: error("缺少密钥用途")
                            val key = offbankDeviceKey(scope, call.argument<Boolean>("existing") == true || call.method == "offbankDeviceSign")
                            if (call.method == "offbankDeviceSign") {
                                val message = call.argument<String>("message")?.toByteArray(Charsets.UTF_8)
                                    ?: error("缺少签名原文")
                                require(message.size <= 512)
                                result.success(java.security.Signature.getInstance("SHA256withECDSA").run {
                                    initSign(key.privateKey)
                                    update(message)
                                    sign()
                                })
                            } else {
                                val publicKey = key.certificate.publicKey as java.security.interfaces.ECPublicKey
                                fun coordinate(value: java.math.BigInteger): ByteArray {
                                    val bytes = value.toByteArray()
                                    val significant = if (bytes.size == 33 && bytes[0] == 0.toByte()) bytes.copyOfRange(1, 33) else bytes
                                    require(significant.size <= 32)
                                    return ByteArray(32 - significant.size) + significant
                                }
                                result.success(byteArrayOf(4) + coordinate(publicKey.w.affineX) + coordinate(publicKey.w.affineY))
                            }
                        } catch (_: Exception) {
                            result.error("offbank_device", "本机清算会话密钥不可用", null)
                        }
                    }
                    "isDeviceRooted" -> {
                        result.success(checkRoot())
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, permissionsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestNotificationPermission" -> requestNotificationPermission(result)
                    "getNotificationPermissionStatus" ->
                        result.success(isNotificationPermissionGranted())
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/system_protected_data")
            .setMethodCallHandler { call, result ->
                var stage = when (call.method) {
                    "prepareRecords" -> "prepare_records"
                    "protectUserDatabase" -> "user_directory_argument"
                    "compareRecords" -> "compare_records"
                    "eraseObsoleteDataMaterial" -> "obsolete_material_cleanup"
                    else -> "unsupported_method"
                }
                try {
                    when (call.method) {
                        "prepareRecords" -> result.success(prepareProtectedRecords())
                        "protectUserDatabase" -> {
                            val directory = call.argument<String>("directory") ?: throw IllegalArgumentException()
                            stage = "user_directory_path"
                            // 输入和系统目录统一规范化，后续保护、遍历沿用同一个根。 / The input and system directory are unified and standardized, and the follow-up protection and traversal follow the same root.
                            val root = filesDir.canonicalFile
                            require(File(directory).canonicalFile == root)
                            stage = "user_directory_protect"
                            protectAppDirectory(root)
                            stage = "user_database_list"
                            for (file in root.listFiles() ?: throw IllegalStateException()) {
                                if (file.name == "citizenapp_user.isar" || file.name.startsWith("citizenapp_user.isar.")) {
                                    stage = "user_database_type"
                                    require(file.isFile && file.absolutePath == file.canonicalPath)
                                    stage = "user_database_permissions"
                                    android.system.Os.chmod(file.path, 384)
                                    stage = "user_database_verify"
                                    require((android.system.Os.stat(file.path).st_mode and 511) == 384)
                                }
                            }
                            result.success(null)
                        }
                        "compareRecords" -> { result.success(compareProtectedRecord(call)) }
                        "eraseObsoleteDataMaterial" -> { eraseObsoleteDataMaterial(); result.success(null) }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    // 正式包只记录固定阶段、异常类型和errno，禁止输出路径、参数或异常正文。 / The official package only records fixed stages, abnormal types and errno, and prohibits output paths, parameters or abnormal text.
                    val type = error.javaClass.simpleName
                    val errno = (error as? android.system.ErrnoException)?.errno
                    android.util.Log.e("CitizenAppStorage", "stage=$stage type=$type errno=${errno ?: 0}")
                    result.error("system_protection_unavailable", "系统保护存储不可用",
                        mapOf("stage" to stage, "type" to type, "errno" to errno))
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updateChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPackageInfo" -> {
                        val packageInfo = packageManager.getPackageInfo(packageName, 0)
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            packageInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            packageInfo.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "packageName" to packageName,
                                "versionName" to (packageInfo.versionName ?: ""),
                                "versionCode" to versionCode,
                            )
                        )
                    }
                    "checkStoreUpdate" -> {
                        AppUpdateManagerFactory.create(this).appUpdateInfo
                            .addOnSuccessListener { info ->
                                result.success(mapOf(
                                    "available" to (info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE),
                                    "versionCode" to info.availableVersionCode().toLong()
                                ))
                            }
                            .addOnFailureListener {
                                result.error("STORE_CHECK_FAILED", "无法读取Google Play更新状态", null)
                            }
                    }
                    "openStore" -> {
                        try {
                            // 只打开本应用的Google Play商品页，不交付APK或未知来源授权。 / Only open the Google Play product page of this application, and do not deliver APK or authorization from unknown sources.
                            startActivity(Intent(Intent.ACTION_VIEW,
                                Uri.parse("https://play.google.com/store/apps/details?id=$packageName"))
                                .setPackage("com.android.vending"))
                            result.success(true)
                        } catch (_: Exception) {
                            result.error("STORE_UNAVAILABLE", "无法打开Google Play商店", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        chatOpenChannel?.setStreamHandler(null)
        chatOpenChannel = null
        chatOpenSink = null
        flutterEngine.renderer.removeIsDisplayingFlutterUiListener(launchDisplayListener)
        launchChannel?.setMethodCallHandler(null)
        launchChannel = null
        sdkChannel?.dispose(isFinishing && !isChangingConfigurations)
        sdkChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (chatMediaChannel?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
    override fun onDestroy() {
        launchArtwork?.let { artwork ->
            artwork.removeCallbacks(launchExit)
            artwork.removeCallbacks(launchWithoutSystemSplash)
            (artwork.parent as? ViewGroup)?.removeView(artwork)
        }
        launchArtwork = null
        chatMediaChannel?.dispose()
        chatStorageChannel?.dispose()
        chatMediaChannel = null
        chatStorageChannel = null
        networkGeneration++
        networkCallback?.let { (getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(it) }
        networkCallback = null
        squareMediaChannel?.dispose()
        squareMediaChannel = null
        super.onDestroy()
    }

    /// 广场发帖通知渠道（Android 8+）：高优先级=横幅+系统提示音。FCM payload 的 / Square posting notification channel (Android 8+): high priority = banner + system prompt. FCM payload's
    /// channel_id='square_posts' 命中此渠道；不建则声音由系统默认渠道决定（可能无声）。 / channel_id='square_posts' hits this channel; if it is not built, the sound is determined by the system's default channel (may be silent).
    private fun ensureSquarePostNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(SQUARE_POST_CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            SQUARE_POST_CHANNEL_ID,
            "广场动态",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "关注的人发布新动态/文章时通知"
            enableVibration(true)
            // IMPORTANCE_HIGH 渠道默认带系统提示音，不覆盖 sound 即用默认铃声。 / The IMPORTANCE_HIGH channel has a system prompt by default, and the default ringtone is used if the sound is not overwritten.
        }
        manager.createNotificationChannel(channel)
    }

    private fun isNotificationPermissionGranted(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return true
        }
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (isNotificationPermissionGranted()) {
            result.success(true)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        if (pendingNotificationPermissionResult != null) {
            result.error("REQUEST_IN_PROGRESS", "通知权限申请正在进行中", null)
            return
        }

        // 通知权限只在用户确认首启说明后申请；拒绝不会阻塞 App 使用。 / The notification permission is only applied after the user confirms the first opening instructions; refusal will not block the use of the App.
        pendingNotificationPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            notificationPermissionRequestCode
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (requestCode == notificationPermissionRequestCode) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingNotificationPermissionResult?.success(granted)
            pendingNotificationPermissionResult = null
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun checkRoot(): Boolean {
        val suPaths = arrayOf(
            "/system/bin/su", "/system/xbin/su", "/sbin/su",
            "/data/local/xbin/su", "/data/local/bin/su",
            "/system/sd/xbin/su", "/system/bin/failsafe/su",
            "/data/local/su", "/su/bin/su",
            "/system/app/Superuser.apk",
            "/system/app/SuperSU.apk",
        )
        for (path in suPaths) {
            if (File(path).exists()) return true
        }
        val buildTags = android.os.Build.TAGS
        if (buildTags != null && buildTags.contains("test-keys")) return true
        if (File("/sbin/.magisk").exists()) return true
        if (File("/data/adb/magisk").exists()) return true
        return false
    }
    /** 平台给出的凭据加密根是唯一允许入口；不接受外部目录或设备保护存储。 / The credentials encrypted root given by the platform is the only allowed entrance; external directories or device protection storage are not accepted. */
    private fun protectAppDirectory(directory: File): File {
        require(!isDeviceProtectedStorage) { "凭据加密存储不可用" }
        if (android.os.Build.VERSION.SDK_INT >= 24) {
            val users = getSystemService(android.os.UserManager::class.java)
            require(users != null && users.isUserUnlocked) { "系统保护存储不可用" }
        }
        val support = filesDir.canonicalFile
        require(directory.absoluteFile.path == directory.canonicalPath)
        require(directory.canonicalPath == support.path ||
            directory.canonicalPath.startsWith(support.path + File.separator))
        require(directory.exists() || directory.mkdirs())
        require(directory.isDirectory && directory.setReadable(false, false) &&
            directory.setWritable(false, false) && directory.setExecutable(false, false))
        require(directory.setReadable(true, true) && directory.setWritable(true, true) &&
            directory.setExecutable(true, true))
        require((android.system.Os.stat(directory.path).st_mode and 511) == 448)
        return directory
    }

    // 从实际句柄复核目录、属主及0700权限，保留拒绝链接和FIFO的同步修复。 / Review the directory, the master and 0700 permissions from the actual handle, and keep the synchronous repair of the rejection link and FIFO.
    private fun syncProtectedDirectory(file: File) {
        val flags = android.system.OsConstants.O_RDONLY or
            android.system.OsConstants.O_NOFOLLOW or android.system.OsConstants.O_NONBLOCK
        val descriptor = android.system.Os.open(file.path, flags, 0)
        try {
            val info = android.system.Os.fstat(descriptor)
            require(android.system.OsConstants.S_ISDIR(info.st_mode) &&
                info.st_uid == android.os.Process.myUid() && (info.st_mode and 511) == 448)
            android.system.Os.fsync(descriptor)
        } finally {
            android.system.Os.close(descriptor)
        }
    }

    private fun prepareProtectedRecords(): String {
        val root = protectAppDirectory(File(filesDir.canonicalFile, "citizenapp_records"))
        for (file in root.listFiles() ?: throw IllegalStateException("记录目录不可读")) {
            require(isCitizenProtectedRecordName(file.name, auxiliary = true) && file.isFile && file.absolutePath == file.canonicalPath)
            require(file.setReadable(false, false) && file.setWritable(false, false) &&
                file.setReadable(true, true) && file.setWritable(true, true))
            require((android.system.Os.stat(file.path).st_mode and 511) == 384)
        }
        syncProtectedDirectory(root)
        return root.path
    }

    /** 原生比较与提交在同一文件锁内完成，拒绝其他isolate已经提交的旧快照。 / The native comparison and submission are completed in the same file lock, and the old snapshots submitted by other isolates are rejected. */
    private fun compareProtectedRecord(call: io.flutter.plugin.common.MethodCall): Boolean {
        val args = call.arguments as? Map<*, *> ?: throw IllegalArgumentException("记录参数无效")
        require(args.keys == setOf("name", "expected", "next"))
        val name = args["name"] as? String ?: throw IllegalArgumentException("记录名称无效")
        require(isCitizenProtectedRecordName(name))
        val expected = args["expected"]
        require(expected == null || expected is String)
        val next = args["next"] as? String ?: throw IllegalArgumentException("记录内容无效")
        val bytes = next.toByteArray(Charsets.UTF_8)
        require(bytes.size <= 262144)
        val parsed = org.json.JSONObject(next)
        for (key in parsed.keys()) require(parsed.get(key) is String)
        val root = File(prepareProtectedRecords())
        val target = File(root, name)
        val part = File(root, name + ".part")
        val lock = File(root, name + ".lock")
        java.io.RandomAccessFile(lock, "rw").use { handle ->
            handle.channel.lock().use {
                require(target.absolutePath == target.canonicalPath && part.absolutePath == part.canonicalPath)
                val current = if (target.exists()) target.readText(Charsets.UTF_8) else null
                if (current != expected) return false
                android.system.Os.chmod(lock.path, 384)
                java.io.FileOutputStream(part).use { output ->
                    android.system.Os.chmod(part.path, 384)
                    output.write(bytes); output.fd.sync()
                }
                android.system.Os.rename(part.path, target.path)
                prepareProtectedRecords()
                check(target.readText(Charsets.UTF_8) == next)
                return true
            }
        }
    }

    /** 旧材料只允许精确删除，不能生成、解封或转成新存储。 / Old materials are only allowed to be accurately deleted, and cannot be generated, unblocked or converted into new storage. */
    private fun eraseObsoleteDataMaterial() {
        val keys = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val pluginAliases = setOf(packageName + ".FlutterSecureStoragePluginKey",
            packageName + ".FlutterSecureStoragePluginKeyOAEP")
        for (alias in keys.aliases().toList()) {
            if (Regex("^citizen_device_data_key_[0-9]+$").matches(alias) || alias in pluginAliases) {
                keys.deleteEntry(alias)
                check(!keys.containsAlias(alias)) { "旧App数据材料仍存在" }
            }
        }
        for (name in listOf("FlutterSecureStorage", "FlutterSecureKeyStorage")) {
            val preferences = getSharedPreferences(name, android.content.Context.MODE_PRIVATE)
            check(preferences.edit().clear().commit() && preferences.all.isEmpty())
        }
    }


}

/** 主记录及辅助锁/残片的唯一白名单；原生检查仍逐项验证文件类型与路径。 / The unique white list of main records and auxiliary locks/remnants; native inspection still verifies the file type and path item by item. */
internal fun isCitizenProtectedRecordName(name: String, auxiliary: Boolean = false): Boolean {
    val main = setOf("identity.json", "lock.json", "registration.json")
    return name in main || (auxiliary && main.any { name == "$it.lock" || name == "$it.part" })
}

/** 为用户已发起的 MWP 请求提供有限的前台执行时间，不持有支付资料。 / Provide limited front-end execution time for MWP requests initiated by users without holding payment information. */
class TopupHandshakeService : Service() {
    companion object {
        private const val CHANNEL = "topup_in_flight"
        private const val NOTIFICATION_ID = 170518
        internal const val MAX_MILLIS = 170_000L
        private val leases = mutableMapOf<String, MethodChannel.Result?>()
        private var running: TopupHandshakeService? = null
        private var starting = false

        // Flutter 通道和 Service 生命周期均在主线程。只有 startForeground 成功后确认就绪。 / Flutter channel and Service lifecycle are both in the main thread. Only startForeground is confirmed to be ready after success.
        fun hold(context: Context, leaseId: String, duration: Int, result: MethodChannel.Result) {
            if (leases.containsKey(leaseId)) {
                result.success(running != null)
                return
            }
            running?.let { service ->
                // 已在运行的短服务只授予能覆盖完整请求时限的租约。
                val coversDeadline = service.deadline - SystemClock.elapsedRealtime() >= duration
                if (coversDeadline) leases[leaseId] = null
                result.success(coversDeadline)
                return
            }
            leases[leaseId] = result
            if (starting) return
            starting = true
            try {
                val intent = Intent(context, TopupHandshakeService::class.java)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                else context.startService(intent)
            } catch (_: Exception) {
                starting = false
                finishLeases(false)
            }
        }

        fun release(leaseId: String) {
            leases.remove(leaseId)?.success(false)
            if (leases.isEmpty()) running?.finish("android_hold_released")
        }

        private fun finishLeases(ready: Boolean) {
            val replies = leases.values.filterNotNull()
            if (ready) leases.keys.toList().forEach { leases[it] = null }
            else leases.clear()
            replies.forEach { it.success(ready) }
        }

        private fun phase(state: String) {
            Log.i("CitizenTopup", "[CitizenTopup] stage=payment state=$state")
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private val expire = Runnable { finish("android_hold_expired") }
    private var deadline = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        starting = false
        try {
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                requireNotNull(getSystemService(NotificationManager::class.java)).createNotificationChannel(
                    NotificationChannel(CHANNEL, "公民充值", NotificationManager.IMPORTANCE_LOW)
                )
                Notification.Builder(this, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            val notification = builder.setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle("公民充值")
                .setContentText("正在与付款钱包连接")
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            running = this
            if (leases.isEmpty()) {
                finish("android_hold_released")
            } else {
                phase("android_hold_ready")
                deadline = SystemClock.elapsedRealtime() + MAX_MILLIS
                handler.postDelayed(expire, MAX_MILLIS)
                finishLeases(true)
            }
        } catch (_: Exception) {
            finishLeases(false)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int) = finish("android_hold_expired")

    override fun onTimeout(startId: Int, fgsType: Int) = finish("android_hold_expired")

    private fun finish(state: String) {
        if (running !== this) return
        running = null
        handler.removeCallbacks(expire)
        finishLeases(false)
        phase(state)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        handler.removeCallbacks(expire)
        if (running === this) {
            running = null
            finishLeases(false)
        }
        super.onDestroy()
    }
}

/** App现有原生入口只调用正式SDK公共对象；不暴露Core或JNI私有句柄。 */
// 跨 Flutter 引擎交接同一进程内的 SDK 存储空间。
// 每个进程只保留一个实例。释放回执之前保留原实例及其关闭进度。
internal class SdkInstance<T : Any> {
    private var instance: T? = null
    private var configuration: String? = null
    private var closing = false

    @Synchronized fun open(key: String, create: () -> T): T {
        check(!closing)
        instance?.let {
            require(configuration == key)
            return it
        }
        return create().also {
            instance = it
            configuration = key
        }
    }

    @Synchronized fun closing(): T? = instance.takeIf { closing }

    @Synchronized fun beginClose(value: T) {
        check(instance === value)
        closing = true
    }

    @Synchronized fun released(value: T) {
        check(instance === value && closing)
        instance = null
        configuration = null
        closing = false
    }
}

internal class SdkSessionHandoff private constructor(
    private val previous: CompletableFuture<Void>,
    private val released: CompletableFuture<Void>,
) {
    class Queue {
        private var tail = CompletableFuture.completedFuture<Void>(null)

        @Synchronized fun attach(): SdkSessionHandoff {
            val released = CompletableFuture<Void>()
            return SdkSessionHandoff(tail, released).also { tail = released }
        }

        @Synchronized fun isLatest(page: SdkSessionHandoff): Boolean = tail === page.released
    }

    private val accepted = mutableSetOf<CompletableFuture<Void>>()
    private var closing = false

    fun beforeOpen(): CompletableFuture<Void> = previous.thenApply { null }

    @Synchronized fun accept(): CompletableFuture<Void>? {
        if (closing) return null
        return CompletableFuture<Void>().also { request ->
            accepted.add(request)
            request.whenComplete { _, _ -> synchronized(this) { accepted.remove(request) } }
        }
    }

    fun close(release: () -> CompletableFuture<Void>): CompletableFuture<Void> {
        val requests = synchronized(this) {
            if (closing) return released.thenApply { null }
            closing = true
            accepted.toTypedArray()
        }
        // 即使本代从未打开 SDK，也必须把上一代的关闭结果传下去。
        CompletableFuture.allOf(*requests).thenCompose { previous }
            .thenCompose { release() }.whenComplete { _, error ->
                if (error == null) released.complete(null) else released.completeExceptionally(error)
            }
        return released.thenApply { null }
    }

}

// 签名结果仅交付两端约定的公开字段。
object SigningOutcomeMessage {
    fun encode(outcome: CitizenSigningOutcome): Map<String, Any> {
        val account = mapOf("accountId" to outcome.accountId(), "payloadHash" to outcome.payloadHash())
        return when (outcome) {
            is CitizenSigningOutcome.Completed -> account + ("signature" to outcome.signature.bytes())
            is CitizenSigningOutcome.ExternalPending -> account + mapOf(
                "transport" to when (outcome.transport) {
                    CitizenExternalSignerTransport.QR_V1 -> "qrV1"
                },
                "expiresAt" to outcome.expiresAt,
                "sessionId" to outcome.sessionId,
                "transportRequest" to outcome.transportRequest,
            )
        }
    }
}

private class CitizenAppSdkChannel(private val activity: FlutterFragmentActivity, engine: FlutterEngine) : DefaultLifecycleObserver {
    private val main = Handler(Looper.getMainLooper())
    private val workers = Executors.newCachedThreadPool()
    private companion object {
        const val TRANSFER_DIAGNOSTICS_TAG = "CitizenSdkTx"
        val transferTraceId = Regex("0x[0-9a-f]{32}")
        val handoffs = SdkSessionHandoff.Queue()
        val instance = SdkInstance<CitizenSdk>()
        val teardown = Executors.newSingleThreadScheduledExecutor()
        val listener = java.util.concurrent.atomic.AtomicReference<CitizenSdkEvents.Listener?>()
    }
    private val handoff = handoffs.attach()
    @Volatile private var eventListener: CitizenSdkEvents.Listener? = null
    private val openLock = Any()
    @Volatile private var detached = false
    private val closeLock = Any()
    private var closing: CompletableFuture<Any?>? = null
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "citizenapp/sdk")
    private var events: EventChannel.EventSink? = null
    private val sessions = ConcurrentHashMap<String, CitizenSdk>()
    private val resources = ConcurrentHashMap<String, Any>()
    private val resourceOwners = ConcurrentHashMap<String, String>()
    private val closedResources = ConcurrentHashMap<String, String>()
    private val operations = ConcurrentHashMap<String, CitizenSdkOperation<*>>()
    private val queries = ConcurrentHashMap.newKeySet<CompletableFuture<Any?>>()
    private val textures = ConcurrentHashMap<String, TextureRegistry.SurfaceTextureEntry>()
    private val renderer = engine.renderer
    private fun traceTransfer(id: String?, stage: String, outcome: String = "-") {
        if (id != null) {
            Log.d(TRANSFER_DIAGNOSTICS_TAG, "CITIZENAPP_ANDROID_TX_DIAG stage=$stage " +
                "mono_ns=${SystemClock.elapsedRealtimeNanos()} transfer_id=$id result=$outcome")
        }
    }
    init {
        EventChannel(engine.dartExecutor.binaryMessenger,"citizenapp/sdk/events").setStreamHandler(object: EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { events=sink }
            override fun onCancel(arguments: Any?) { events=null }
        })
        activity.lifecycle.addObserver(this)
        channel.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*,*> ?: emptyMap<Any,Any>()
            val transferId = if (call.method == "confirmOnchainTransfer" &&
                Log.isLoggable(TRANSFER_DIAGNOSTICS_TAG, Log.DEBUG)) {
                (args["diagnosticTransferId"] as? String)?.takeIf(transferTraceId::matches)
            } else null
            traceTransfer(transferId, "android_channel_receive")
            val request = handoff.accept()
            if (request == null) {
                fail(result, CitizenSdkException(CitizenSdkErrorCode.CANCELLED, "SDK channel is closing"), transferId)
                return@setMethodCallHandler
            }
            fun reply(value: Any?, error: Throwable?) {
                if (error != null) fail(result, error, transferId) else main.post {
                    traceTransfer(transferId, "android_flutter_result", "success")
                    result.success(value)
                }
                request.complete(null)
            }
            try {
                if (call.method == "openCapture") {
                    openCapture(args).whenComplete(::reply)
                } else {
                    val admission = if (call.method == "open") handoff.beforeOpen().thenCompose {
                        val pending = instance.closing()
                        if (pending == null) ready(null) else closeInstance(pending)
                    }.handle<Any?> { _, error ->
                        if (error != null) throw CitizenSdkException(
                            CitizenSdkErrorCode.INTERNAL, "Previous Android SDK session could not be closed",
                        )
                        null
                    } else ready(null)
                    admission.thenComposeAsync({
                        traceTransfer(transferId, "android_channel_worker")
                        dispatch(call.method,args)
                    }, workers).whenComplete(::reply)
                }
            } catch (error: Throwable) {
                reply(null,error)
            }
        }
    }
    fun dispose(exiting: Boolean) {
        val exit = exiting && handoffs.isLatest(handoff)
        detached = true
        eventListener?.let { listener.compareAndSet(it, null) }
        activity.lifecycle.removeObserver(this)
        channel.setMethodCallHandler(null)
        events = null
        sessions.values.forEach {
            runCatching { it.detachActivity(activity) }.onFailure { error -> logCloseFailure("activity", error) }
        }
        handoff.close {
            val pending = queries.toList() + operations.values.map { it.future }
            CompletableFuture.allOf(*pending.map { it.handle { _, _ -> null } }.toTypedArray()).thenComposeAsync({
                val session = sessions.entries.singleOrNull()
                if (session == null) {
                    CompletableFuture.completedFuture<Void>(null)
                } else {
                    val (owner, value) = session
                    closePageResources(owner).handle { _, error ->
                        if (error != null) {
                            logCloseFailure("resources", error)
                            instance.beginClose(value)
                        }
                        exit || error != null
                    }.thenCompose { release ->
                        // 失败的关闭仍归进程所有者。下次 open 会续清同一实例。
                        if (release) closeInstance(value).handle<Void> { _, _ -> null }
                        else CompletableFuture.completedFuture<Void>(null)
                    }
                }
            }, teardown)
        }.whenComplete { _, error ->
            if (error != null) logCloseFailure("detach", error)
            workers.shutdown()
        }
    }
    override fun onStart(owner:LifecycleOwner) { sessions.values.forEach { it.attachActivity(activity) } }
    override fun onStop(owner:LifecycleOwner) { sessions.values.forEach { it.detachActivity(activity) } }
    private fun text(a:Map<*,*>,key:String)=a[key] as String
    private fun data(a:Map<*,*>,key:String)=a[key] as ByteArray
    private fun number(a:Map<*,*>,key:String)=(a[key] as Number).toLong()
    // Flutter 整数仅接受 Int 或 Long，禁止小数截断为有效资金参数。
    private fun fundingNumber(a: Map<*, *>, key: String): Long = when (val value = a[key]) {
        is Int -> value.toLong()
        is Long -> value
        else -> throw IllegalArgumentException("资金参数必须是整数")
    }
    private fun sdk(a:Map<*,*>)=sessions[text(a,"session")] ?: throw CitizenSdkException(CitizenSdkErrorCode.INVALID_HANDLE,"App SDK session is closed")
    private fun block(a:Map<*,*>):CitizenBlockRef { val b=a["block"] as Map<*,*>;return CitizenBlockRef(data(b,"hash"),text(b,"number"),CitizenFinality.valueOf(text(b,"finality").uppercase())) }
    private fun id(owner:String,value:Any):String=java.util.UUID.randomUUID().toString().also { resources[it]=value;resourceOwners[it]=owner }
    private fun emit(owner:String,type:String,fields:Map<String,Any?> = emptyMap()) { main.post {events?.success(mapOf("session" to owner,"type" to type)+fields)} }
    private fun fail(result:MethodChannel.Result, thrown:Throwable, transferId: String? = null) {
        var error=thrown
        while((error is java.util.concurrent.CompletionException || error is java.util.concurrent.ExecutionException)&&error.cause!=null)error=error.cause!!
        val native=error as? CitizenSdkException
        main.post {
            traceTransfer(transferId, "android_flutter_result", "failed")
            result.error("citizensdk."+(native?.code?.name?.lowercase() ?: "invalid_argument"),native?.message ?: "App SDK input or result is invalid",mapOf("stage" to (native?.stage?.name?.lowercase() ?: "validation")))
        }
    }

    private fun event(owner:String,value:CitizenSdkEvents.Event) {
        val fields=when(value){
            is CitizenSdkEvents.Event.HistoryChanged->emptyMap()
            is CitizenSdkEvents.Event.WalletChanged->emptyMap()
            is CitizenSdkEvents.Event.FinalizedBlockChanged->mapOf("finalized" to wire(value.finalized))
            is CitizenSdkEvents.Event.LifecycleChanged->mapOf("lifecycle" to wire(value.lifecycle))
            is CitizenSdkEvents.Event.CapabilitiesChanged->mapOf("snapshot" to wire(value.capabilities))
        }
        emit(owner,value.javaClass.simpleName.replaceFirstChar { it.lowercase() },fields+mapOf("sequence" to value.sequence))
    }
    private fun ready(value:Any?):CompletableFuture<Any?> = CompletableFuture.completedFuture(value)
    private fun tracked(value:CompletableFuture<Any?>):CompletableFuture<Any?> {queries.add(value);value.whenComplete {_,_->queries.remove(value)};return value}
    private fun future(value:CompletableFuture<*>):CompletableFuture<Any?> = tracked(value.thenApply { wire(it) })
    // 按设备日志标签启用。只记录字段名、固定错误、错误枚举和单调时钟，不输出参数值或异常堆栈。
    private fun prepareTransaction(args: Map<*, *>): CompletableFuture<Any?> {
        val tag = "CitizenTxPrepare"
        if (!Log.isLoggable(tag, Log.DEBUG)) {
            return future(sdk(args).prepareTransaction(data(args, "sourceAccountId"), data(args, "callData")))
        }
        val start = System.nanoTime()
        var step = "input"
        var field = "session"
        fun elapsed(since: Long) = (System.nanoTime() - since) / 1000
        fun failure(thrown: Throwable, at: String, inputField: String, since: Long) {
            var error = thrown
            while (error is java.util.concurrent.CompletionException || error is java.util.concurrent.ExecutionException || error is java.lang.reflect.InvocationTargetException) {
                error = error.cause ?: break
            }
            val native = error as? CitizenSdkException
            val message = error.message.orEmpty()
            val safeMessage = when (message) {
                "App SDK session is closed",
                "sourceAccountId must contain exactly 32 bytes",
                "callData must contain 1..1 MiB bytes",
                "Core返回不匹配或重复的交易准备",
                "callData 缺少 pallet/call index",
                "callData 的 pallet index 不存在",
                "callData 的 call index 不存在" -> message
                else -> if (native?.code == CitizenSdkErrorCode.INVALID_ARGUMENT &&
                    message.startsWith("callData 无法按当前 metadata 完整解码：")
                ) "callData 无法按当前 metadata 完整解码" else "unclassified"
            }
            val failedField = when {
                inputField != "unknown" -> inputField
                safeMessage.startsWith("sourceAccountId") -> "sourceAccountId"
                safeMessage.startsWith("callData") -> "callData"
                else -> "unknown"
            }
            Log.d(tag, "step=$at request=$start result=error field=$failedField type=${error.javaClass.simpleName} code=${native?.code ?: "none"} sdk_stage=${native?.stage ?: "none"} reason=$safeMessage elapsed_us=${elapsed(since)} total_us=${elapsed(start)}")
        }
        Log.d(tag, "step=entry request=$start")
        try {
            val sdk = sdk(args)
            field = "sourceAccountId"
            val source = data(args, field)
            field = "callData"
            val call = data(args, field)
            Log.d(tag, "step=input request=$start result=ok elapsed_us=${elapsed(start)}")
            step = "sdk_admission"
            field = "unknown"
            val nativeStart = System.nanoTime()
            val request = sdk.prepareTransaction(source, call)
            Log.d(tag, "step=sdk_admission request=$start result=ok elapsed_us=${elapsed(nativeStart)}")
            return tracked(request.whenComplete { _, error ->
                if (error != null) failure(error, "sdk_result", "unknown", nativeStart)
                else Log.d(tag, "step=sdk_result request=$start result=ok elapsed_us=${elapsed(nativeStart)}")
            }.thenApply { result ->
                val wireStart = System.nanoTime()
                try {
                    wire(result).also {
                        Log.d(tag, "step=return request=$start result=ok elapsed_us=${elapsed(wireStart)} total_us=${elapsed(start)}")
                    }
                } catch (error: Throwable) {
                    failure(error, "return", "unknown", wireStart)
                    throw error
                }
            })
        } catch (error: Throwable) {
            failure(error, step, field, start)
            throw error
        }
    }
    private fun resourceFuture(owner:String,value:CompletableFuture<*>):CompletableFuture<Any?> = tracked(value.thenApply { pack(owner,it) })
    private fun pack(owner:String,value:Any?):Any? = when(value){
        is CitizenSdkPreparedWallet,is CitizenWalletInspection,is CitizenQrReview,is CitizenSdkPrivateKey,is CitizenQrTransport -> {
            val rid=id(owner,value!!)
            if(value is CitizenSdkPrivateKey)value.closed.whenComplete {_,_->retire(owner,rid);emit(owner,"privateKeyClosed",mapOf("resource" to rid))}
            when(value){
                is CitizenWalletInspection->mapOf("resource" to rid,"state" to wire(value.state))
                is CitizenQrReview->mapOf("resource" to rid,"document" to wire(value.document),"palletName" to value.palletName,"callName" to value.callName,"callArguments" to value.callArguments)
                is CitizenQrTransport->mapOf("resource" to rid,"profile" to wire(value.profile))
                else->mapOf("resource" to rid)
            }
        }
        else->wire(value)
    }
    private fun operation(owner:String,request:String,value:CitizenSdkOperation<*>) {
        val key=owner+":"+request;operations[key]=value
        value.future.whenComplete { data,error ->
            operations.remove(key)
            if(error==null) emit(owner,"operation",mapOf("request" to request,"value" to pack(owner,data)))
            else { var cause=error;while(cause.cause!=null&&(cause is java.util.concurrent.CompletionException||cause is java.util.concurrent.ExecutionException))cause=cause.cause!!
                val native=cause as? CitizenSdkException
                emit(owner,"operation",mapOf("request" to request,"error" to mapOf("code" to (native?.code?.name ?: "INTERNAL"),"stage" to (native?.stage?.name ?: "TEARDOWN"),"message" to (native?.message ?: "SDK operation failed")))) }
        }
    }
    private fun dispatch(method:String,a:Map<*,*>):CompletableFuture<Any?> {
        if(method=="catalog") {
            val codes=activity.assets.list("chains")!!.filter { it.matches(Regex("citizenchain-[a-z]{2}\\.json")) }.sorted()
            return ready(mapOf("defaultAccountDerivation" to CitizenSdk.defaultAccountDerivation.value,"countries" to codes.map { file -> val code=file.substring(13,15).uppercase();val spec=org.json.JSONObject(activity.assets.open("chains/"+file).bufferedReader().use {it.readText()})
                mapOf("countryCode" to code,"info" to json(spec.getJSONObject("properties")).filterKeys {it in setOf("countryCode","countryName","genesisHash","cc58Format","tokenSymbol","tokenDecimals","enabled","status")}+mapOf("id" to spec.getString("id"),"name" to spec.getString("name"),"chainId" to spec.getString("id"),"protocolId" to spec.getString("protocolId"))) }))
        }
        if(method=="prepareNetwork") {
            val code=text(a,"countryCode");val network=CitizenSdk.prepareNetwork(activity,code,(a["modules"] as Number).toInt());val raw=activity.assets.open("chains/citizenchain-"+code.lowercase()+".json").use {it.readBytes()};val spec=org.json.JSONObject(String(raw,Charsets.UTF_8))
            return ready(mapOf("countryCode" to code,"configurationData" to raw,"info" to json(spec.getJSONObject("properties"))+mapOf("chainId" to network.chainId,"protocolId" to network.protocolId,"genesisHash" to network.genesisHash)))
        }

        if (method == "open") {
            return synchronized(openLock) {
                if (detached) throw CitizenSdkException(CitizenSdkErrorCode.CANCELLED, "SDK channel is closing")
                val owner = text(a, "session")
                check(sessions.isEmpty() || sessions.containsKey(owner))
                val modules = (a["modules"] as Number).toInt()
                val country = if (modules == CitizenSdkModules.QR) "" else a["countryCode"] as? String ?: "CN"
                val route = CitizenSdkEvents.Listener { event(owner, it) }
                eventListener = route
                listener.set(route)
                val value = try {
                    instance.open("$modules:$country") {
                        val context = activity.applicationContext
                        val network = if (country.isEmpty()) null else CitizenSdk.prepareNetwork(context, country, modules)
                        CitizenSdk.open(context, CitizenSdkEvents.Listener { listener.get()?.onEvent(it) }, modules, network)
                            .also { Log.i("CitizenSdk", "SDK实例已创建") }
                    }
                } catch (error: Throwable) {
                    listener.compareAndSet(route, null)
                    throw error
                }
                sessions[owner] = value
                if (detached) listener.compareAndSet(route, null)
                main.post {
                    if (!detached && activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
                        value.attachActivity(activity)
                        Log.i("CitizenSdk", "SDK实例已接入页面")
                    }
                }
                ready(mapOf(
                    "storageScope" to value.storageScope,
                    "lifecycle" to wire(value.lifecycle),
                    "chainDiagnostics" to Log.isLoggable("CitizenSdkTx", Log.DEBUG),
                ))
            }
        }
        if(method=="verify")return ready(CitizenSdk.verify(data(a,"accountId"),data(a,"signature"),data(a,"message")))
        if(method=="encodeSigningPayload")return ready(CitizenSdk.encodePayload(payload(a)))
        if(method=="prepareTransaction")return prepareTransaction(a)
        val owner=text(a,"session");val s=sdk(a)
        if(method=="operation") {
            val request=text(a,"request");val name=text(a,"name")
            val op:CitizenSdkOperation<*> = when(name){
                "getWalletState"->s.getWalletState()
                "inspectWallets"->s.inspectWallets()
                "prepareWalletCreation"->s.prepareWalletCreation((a["wordCount"] as Number).toInt(),(a["password"] as? String ?: "").toByteArray(Charsets.UTF_8))
                "importWallet"->s.importWallet(text(a,"mnemonic").toByteArray(Charsets.UTF_8),(a["password"] as? String ?: "").toByteArray(Charsets.UTF_8))
                "addAccounts"->s.addWalletAccounts(text(a,"mnemonic").toByteArray(Charsets.UTF_8),(a["password"] as? String ?: "").toByteArray(Charsets.UTF_8),(a["indices"] as List<*>).map {(it as Number).toInt()}.toIntArray(),CitizenAccountDerivation.values().single {it.value==(a["derivation"] as Number).toInt()})
                "addNextAccount"->s.addNextWalletAccount(text(a,"mnemonic").toByteArray(Charsets.UTF_8),(a["password"] as? String ?: "").toByteArray(Charsets.UTF_8),CitizenAccountDerivation.values().single {it.value==(a["derivation"] as Number).toInt()})
                "importColdAccount"->if(text(a,"account").startsWith("0x"))s.importColdAccount(hex(text(a,"account")),text(a,"nameValue")) else s.importColdAccount(text(a,"account"),text(a,"nameValue"))
                "setActiveAccount"->s.setActiveWalletAccount(hex(text(a,"accountId")))
                "setActiveWallet"->s.setActiveWallet(text(a,"revision"),number(a,"walletIndex"))
                "renameWallet"->s.renameWallet(text(a,"revision"),number(a,"walletIndex"),text(a,"nameValue"))
                "renameAccount"->s.renameAccount(hex(text(a,"accountId")),text(a,"nameValue"))
                "deleteAccount"->s.deleteAccount(hex(text(a,"accountId")))
                "deleteWallet"->s.deleteWallet()
                "signAndDeleteWallet"->s.signAndDeleteWallet()
                "reconcileCleanup"->s.reconcileWalletCleanup()
                "reorderAccounts"->s.reorderWalletAccounts(text(a,"revision"),(a["accountIds"] as List<*>).map {hex(it as String)})
                "sign"->s.sign(hex(text(a,"accountId")),data(a,"message"))
                "beginSigning" -> {
                    val transform = when (text(a, "transform")) {
                        "raw" -> CitizenSigningTransform.RAW
                        "substrateSigningPayload" -> CitizenSigningTransform.SUBSTRATE_SIGNING_PAYLOAD
                        "blake2Domain" -> CitizenSigningTransform.BLAKE2_DOMAIN
                        else -> throw IllegalArgumentException("Invalid signing transform")
                    }
                    s.beginSigning(CitizenSigningIntent(
                        hex(text(a, "accountId")),
                        data(a, "payload"),
                        transform,
                        data(a, "domain"),
                        if (a["transport"] == null) null else CitizenExternalSignerTransport.QR_V1,
                        (a["opaqueAction"] as Number).toInt(),
                        number(a, "ttlSeconds"),
                    ))
                }
                "consumeExternalSignature"->s.consumeExternalSignature(text(a,"signingSession"),text(a,"response"))
                "commitWallet"->(owned(owner,text(a,"resource")) as CitizenSdkPreparedWallet).commit()
                "repairHot"->(owned(owner,text(a,"resource")) as CitizenWalletInspection).repairHot(number(a,"walletIndex"))
                "diagnosticRename"->(owned(owner,text(a,"resource")) as CitizenWalletInspection).rename(number(a,"walletIndex"),text(a,"nameValue"))
                "diagnosticDelete"->(owned(owner,text(a,"resource")) as CitizenWalletInspection).delete(number(a,"walletIndex"))
                "reviewQrRequest"->s.reviewQrRequest(text(a,"text"))
                "signQrRequest"->s.signQrRequest(owned(owner,text(a,"resource")) as CitizenQrReview)
                else->throw CitizenSdkException(CitizenSdkErrorCode.INVALID_ARGUMENT,"Unknown App SDK operation")
            }
            operation(owner,request,op);return ready(op.operationId)
        }
        return when(method){
            "setTorch"->future((owned(owner,text(a,"resource")) as CitizenSdkQrCapture).setTorch(a["enabled"] as Boolean))
            "cancelOperation"->ready(operations[owner+":"+text(a,"request")]?.cancel() ?: false)
            "setWalletPrompt"->{s.setWalletPrompt(text(a,"title"),text(a,"addAccounts"),text(a,"authorize"),text(a,"cancel"));ready(null)}
            "start"->if (s.lifecycle == CitizenSdkLifecycle.RUNNING) ready(null) else future(s.start())
            "stop"->future(s.stop())
            "getGenesisHash"->ready(s.getGenesisHash())
            "getCapabilities"->ready(wire(s.getCapabilities()))
            "getFinalizedHead"->future(s.getFinalizedHead())
            "getBestHead"->future(s.getBestHead())
            "getSyncStatus" -> {
                val requestId = (a["diagnosticRequestId"] as? Number)?.toLong()
                if (requestId == null) {
                    future(s.getSyncStatus())
                } else {
                    fun logStatus(stage: String, fields: String = "") {
                        val now = System.currentTimeMillis() * 1000
                        Log.d("CitizenSdkTx", "CITIZENSDK_CHAIN_DIAG at_us=$now stage=$stage request_id=$requestId $fields")
                    }
                    logStatus("native_read_start")
                    future(s.getSyncStatus().whenComplete { status, error ->
                        if (error == null) {
                            logStatus("native_read_end", "result=success usable=${status.isUsable}")
                        } else {
                            logStatus("native_read_end", "result=failed")
                        }
                    })
                }
            }
            "getFinalizedBlockAt"->future(s.getFinalizedBlockAt(text(a,"number")))
            "resolveFinalizedBlock"->future(s.resolveFinalizedBlock(data(a,"hash"),text(a,"number")))
            "getBlockHeader"->future(s.getBlockHeader(block(a)))
            "getBlockBody"->future(s.getBlockBody(block(a)))
            "getRuntimeContext"->future(s.getRuntimeContext(block(a)))
            "getStorage"->future(s.getStorage(block(a),data(a,"key")))
            "getStorageBatch"->future(s.getStorageBatch(block(a),(a["keys"] as List<*>).map {it as ByteArray}))
            "getStorageKeysPaged"->future(s.getStorageKeysPaged(block(a),data(a,"prefix"),a["startKey"] as? ByteArray,(a["limit"] as Number).toInt()))
            "callRuntimeApi"->future(s.callRuntimeApi(block(a),text(a,"method"),data(a,"arguments")))
            "getSystemEvents"->future(s.getSystemEvents(block(a)))
            "getAccountBalance"->future(s.getAccountBalance(hex(text(a,"accountId"))))
            "getAccountBalances"->future(s.getAccountBalances((a["accountIds"] as List<*>).map {hex(it as String)}))
            "getAccountNonce"->future(s.getAccountNonce(hex(text(a,"accountId"))))
            "getFeeSnapshot"->future(s.estimateFee(CitizenU128(text(a,"amountFen"))))
            "exportState"->future(s.exportState())
            "importState"->{val value=a["state"] as Map<*,*>;val finalized=value["finalized"] as Map<*,*>;future(s.importState(CitizenChainState(number(value,"formatVersion"),CitizenBlockRef(data(finalized,"hash"),text(finalized,"number"),CitizenFinality.FINALIZED),data(value,"database"))))}
            "previewOnchainTransfer"->future(s.previewOnchainTransfer(data(a,"request")))
            "confirmOnchainTransfer"->future(s.confirmOnchainTransfer(data(a,"request")))
            "cancelOnchainTransfer"->tracked(s.cancelOnchainTransfer(data(a,"request")).thenApply<Any?> { null })
            "getOnchainTransferRecord"->future(s.getOnchainTransferRecord(data(a,"request")))
            "cancelPreparedTransaction"->{s.cancelPreparedTransaction(text(a,"preparationId"));ready(null)}
            "reviewOffbankPay" -> future(s.reviewOffbankPay(text(a, "genesisHash"), text(a, "wallet"),
                text(a, "offbankCid"), text(a, "recipientOffbankCid"), text(a, "recipientAccountId"),
                text(a, "amount"), text(a, "maxFee"), text(a, "requestId"),
                fundingNumber(a, "validUntilMs")).thenApply { it.toString() })
            "reviewMandate" -> future(s.reviewMandate(text(a, "genesisHash"),
                Math.toIntExact(fundingNumber(a, "action")), text(a, "wallet"), text(a, "offbankCid"),
                text(a, "authorizationId"), fundingNumber(a, "validUntilMs"),
                a["terms"]?.let { org.json.JSONObject(it as String) }).thenApply { it.toString() })
            "getOffbankAccount" -> future(s.getOffbankAccount(text(a, "genesisHash"), text(a, "offbankCid"), text(a, "wallet")).thenApply { it.toString() })
            "prepareOffbankOpen" -> future(s.prepareOffbankOpen(text(a, "genesisHash"), text(a, "offbankCid"), text(a, "wallet"), text(a, "amount").toBigInteger()))
            "prepareOffbankDeposit" -> future(s.prepareOffbankDeposit(text(a, "genesisHash"), text(a, "offbankCid"), text(a, "wallet"), text(a, "amount").toBigInteger()))
            "prepareOffbankWithdraw" -> future(s.prepareOffbankWithdraw(text(a, "genesisHash"), text(a, "offbankCid"), text(a, "wallet"), text(a, "amount").toBigInteger(), text(a, "approval")))
            "prepareOffbankClose" -> future(s.prepareOffbankClose(text(a, "genesisHash"), text(a, "offbankCid"), text(a, "wallet"), text(a, "approval")))
            "prepareCitizenPayOnce" -> {
                val genesis = text(a, "genesisHash")
                val payer = text(a, "payer")
                val kind = CitizenSdk.CitizenPayRecipientKind.entries.single { it.wire == text(a, "recipientKind") }
                val subject = CitizenSdk.CitizenPayRecipientSubject(kind, text(a, "recipientCid"))
                val terms = CitizenSdk.CitizenPayTerms(payer, text(a, "recipient"), subject,
                    text(a, "amount").toBigInteger(), text(a, "authorizationId"), fundingNumber(a, "validUntilMs"))
                future(s.prepareCitizenPayOnce(genesis, payer, terms))
            }
            "executePreparedTransaction"->future(s.executePreparedTransaction(text(a,"preparationId")))
            "consumePreparedTransactionQrResponse"->future(s.consumePreparedTransactionQrResponse(text(a,"executionId"),text(a,"response")))
            "cancelPreparedTransactionExecution"->{s.cancelPreparedTransactionExecution(text(a,"executionId"));ready(null)}
            "getTransactionHistory"->future(s.getTransactionHistory(a["beforeExecutionId"] as? String,(a["limit"] as Number).toInt()))
            "syncTransactionHistory"->future(s.syncTransactionHistory())
            "validatePassword"->ready(wire(s.validateWalletPassword(text(a,"password").toByteArray(Charsets.UTF_8))))
            "validateMnemonic"->ready(wire(s.validateWalletMnemonic(text(a,"mnemonic").toByteArray(Charsets.UTF_8),(a["wordCount"] as Number).toInt())))
            "wordSuggestions"->ready(s.walletWordSuggestions(text(a,"prefix").toByteArray(Charsets.UTF_8)))
            "verify"->ready(CitizenSdk.verify(data(a,"accountId"),data(a,"signature"),data(a,"message")))
            "encodeSigningPayload"->ready(CitizenSdk.encodePayload(payload(a)))
            "encodeAccountId"->ready(s.qrEncodeAccountId(hex(text(a,"accountId"))))
            "offbankRequest" -> future(s.offbankRequest(text(a,"request")))
            "parseQr"->ready(wire(s.qrParse(text(a,"text"))))
            "parseForPurpose"->ready(wire(s.parseForPurpose(text(a,"text"),CitizenQrScanPurpose.values().single {it.value==(a["purpose"] as Number).toInt()})))
            "encodeDocument"->ready(wire(if(org.json.JSONObject(text(a,"input")).getInt("kind")==5)s.qrParse(s.qrEncodeAccountId(hex(org.json.JSONObject(text(a,"input")).getString("account_id")))) else s.qrEncodeDocument(content(a))))
            "qrEncoder"->ready(pack(owner,s.qrEncoder(text(a,"text"))))
            "qrDecoder"->ready(pack(owner,s.qrDecoder()))
            "transportNext"->ready(wire((owned(owner,text(a,"resource")) as CitizenQrTransport).next(a["text"] as? String ?: "")))
            "encodeQr"->ready(wire(s.qrEncode(text(a,"text"),(a["scale"] as Number).toInt())))
            "decodeImage"->ready(wire(s.decodeImage(data(a,"bytes"),CitizenQrScanPurpose.values().single {it.value==(a["purpose"] as Number).toInt()})))
            "resetQrScan"->{s.resetQrScan();ready(null)}
            "prepareAccountAuthorization"->ready(wire(s.qrPrepareAccountAuthorization((a["action"] as Number).toInt(),data(a,"payload"),text(a,"accountId"))))
            "createQrSignRequest"->ready(wire(s.qrParse(s.qrCreateSignRequest((a["action"] as Number).toInt(),data(a,"accountId"),data(a,"payload"),number(a,"ttlSeconds")))))
            "validateQrSignResponse"->{s.qrValidateSignResponse(text(a,"signingSession"),text(a,"response"));ready(null)}
            "consumeQrSignResponse"->ready(s.qrConsumeSignResponse(text(a,"response")))
            "cancelQrSignRequest"->ready(s.qrCancelSignRequest(text(a,"requestId")))
            "cancelSigning"->ready(s.cancelSigningSession(text(a,"signingSession")))
            "recoveryPhrase"->{val phrase=(owned(owner,text(a,"resource")) as CitizenSdkPreparedWallet).openRecoveryPhrase();val rid=id(owner,phrase);val bytes=phrase.useCharacters {it.toString().toByteArray(Charsets.UTF_8)};ready(mapOf("resource" to rid,"bytes" to bytes))}
            "openPrivateKey"->resourceFuture(owner,s.openPrivateKey(hex(text(a,"accountId"))))
            "privateKeyReveal"->future((owned(owner,text(a,"resource")) as CitizenSdkPrivateKey).reveal())
            "pauseCapture"->future((owned(owner,text(a,"resource")) as CitizenSdkQrCapture).pause())
            "resumeCapture"->future((owned(owner,text(a,"resource")) as CitizenSdkQrCapture).resume())
            "closeResource"->closeResource(owner,text(a,"resource"))
            "close"->closeSession(owner,s)
            else->throw CitizenSdkException(CitizenSdkErrorCode.INVALID_ARGUMENT,"Unknown App SDK method")
        }
    }
    private fun owned(owner:String,rid:String):Any {check(resourceOwners[rid]==owner);return resources[rid] ?: throw CitizenSdkException(CitizenSdkErrorCode.INVALID_HANDLE,"App SDK resource is closed")}
    private fun closeResource(owner:String,rid:String):CompletableFuture<Any?> {
        if(closedResources[rid]==owner)return ready(null)
        val value=owned(owner,rid)
        val closed:CompletableFuture<*> = when(value){
            is CitizenSdkQrCapture->value.close()
            is CitizenSdkPrivateKey->value.close()
            is CitizenQrTransport->{value.close();CompletableFuture.completedFuture<Void>(null)}
            is CitizenSdkRecoveryPhrase->{value.close();CompletableFuture.completedFuture<Void>(null)}
            is CitizenSdkPreparedWallet->{value.close();CompletableFuture.completedFuture<Void>(null)}
            is CitizenWalletInspection->{value.release();CompletableFuture.completedFuture<Void>(null)}
            is CitizenQrReview->{value.close();CompletableFuture.completedFuture<Void>(null)}
            else->throw CitizenSdkException(CitizenSdkErrorCode.INVALID_HANDLE,"Unknown App SDK resource")
        }
        return closed.thenApply {retire(owner,rid);null}
    }
    private fun retire(owner:String,rid:String) {
        if(resourceOwners[rid]!=owner)return
        closedResources[rid]=owner;resources.remove(rid);resourceOwners.remove(rid);textures.remove(rid)?.release()
    }
    private fun closePageResources(owner: String): CompletableFuture<Void> =
        CompletableFuture.allOf(*resources.keys.filter { resourceOwners[it] == owner }
            .map { closeResource(owner, it) }.toTypedArray())

    private fun closeCause(error: Throwable): Throwable = generateSequence(error) {
        if (it is java.util.concurrent.CompletionException || it is java.util.concurrent.ExecutionException) it.cause else null
    }.last()

    private fun logCloseFailure(stage: String, error: Throwable) {
        val cause = closeCause(error)
        Log.e("CitizenSdk", "SDK关闭失败 stage=$stage code="+((cause as? CitizenSdkException)?.code?.name ?: "OTHER"))
    }

    private fun closeInstance(value: CitizenSdk): CompletableFuture<Any?> = synchronized(closeLock) {
        closing?.takeUnless { it.isDone }?.let { return@synchronized it }
        val result = CompletableFuture<Any?>()
        closing = result
        teardown.execute { stopForClose(value, result, 0) }
        result
    }

    private fun stopForClose(value: CitizenSdk, result: CompletableFuture<Any?>, retry: Int) {
        fun failed(error: Throwable) {
            val cause = closeCause(error)
            if (cause is CitizenSdkException && cause.code == CitizenSdkErrorCode.BUSY && retry < 20) {
                teardown.schedule({ stopForClose(value, result, retry + 1) }, 50, TimeUnit.MILLISECONDS)
            } else {
                logCloseFailure("stop", cause)
                result.completeExceptionally(cause)
            }
        }
        val stopped = try {
            if (value.lifecycle == CitizenSdkLifecycle.RUNNING) value.stop()
            else CompletableFuture.completedFuture<Void>(null)
        } catch (error: Throwable) {
            failed(error)
            return
        }
        // stop 的回执可能仍在 SDK 回调线程。只在独立执行器继续释放。
        stopped.whenCompleteAsync({ _, error ->
            if (error != null) failed(error)
            else {
                instance.beginClose(value)
                finishClose(value, result, 0)
            }
        }, teardown)
    }

    private fun finishClose(value: CitizenSdk, result: CompletableFuture<Any?>, retry: Int) {
        try {
            value.close()
            instance.released(value)
            Log.i("CitizenSdk", "SDK实例已释放")
            result.complete(null)
        } catch (error: Throwable) {
            if (error is CitizenSdkException && error.code == CitizenSdkErrorCode.BUSY && retry < 20) {
                teardown.schedule({ finishClose(value, result, retry + 1) }, 50, TimeUnit.MILLISECONDS)
            } else {
                logCloseFailure("release", error)
                result.completeExceptionally(error)
            }
        }
    }

    private fun closeSession(owner: String, value: CitizenSdk): CompletableFuture<Any?> =
        closePageResources(owner).thenCompose { closeInstance(value) }.thenApply {
            sessions.remove(owner, value)
            closedResources.entries.removeIf { it.value == owner }
            eventListener?.let { listener.compareAndSet(it, null) }
            null
        }

    private fun openCapture(a:Map<*,*>):CompletableFuture<Any?> {
        val owner=text(a,"session");val s=sdk(a);val rid=java.util.UUID.randomUUID().toString();val entry=renderer.createSurfaceTexture();textures[rid]=entry;resourceOwners[rid]=owner
        val listener=object:CitizenSdkQrCapture.Listener {
            override fun onResult(value:CitizenQrScanResult) {emit(owner,"capture",mapOf("resource" to rid,"result" to wire(value)))}
            override fun onError(error:CitizenSdkException) {emit(owner,"capture",mapOf("resource" to rid,"error" to mapOf("code" to error.code.name,"message" to error.message,"stage" to error.stage.name)))}
            override fun onPreview(width:Int,height:Int,rotationDegrees:Int) {emit(owner,"capture",mapOf("resource" to rid,"preview" to mapOf("width" to width,"height" to height,"rotationDegrees" to rotationDegrees)))}
            override fun onClosed() {retire(owner,rid);emit(owner,"capture",mapOf("resource" to rid,"closed" to true))}
            override fun onProgress(value:Int) {emit(owner,"capture",mapOf("resource" to rid,"progress" to value))}
        }
        return s.openCapture(activity,entry.surfaceTexture(),CitizenQrScanPurpose.values().single {it.value==(a["purpose"] as Number).toInt()},listener).handle { value, error ->
            if (error != null) {
                retire(owner,rid)
                throw java.util.concurrent.CompletionException(error)
            }
            if (closedResources[rid]==owner) throw CitizenSdkException(CitizenSdkErrorCode.CANCELLED,"Capture closed before admission")
            resources[rid]=value
            resourceOwners[rid]=owner
            mapOf("resource" to rid,"textureId" to entry.id(),"preview" to mapOf("width" to 1,"height" to 1,"rotationDegrees" to 0))
        }
    }
    private fun payload(a:Map<*,*>):CitizenSigningPayload {
        val fields=org.json.JSONObject(text(a,"fieldsJson"));return when((a["kind"] as Number).toInt()){
            1->CitizenSigningPayload.message(fields.getInt("op_tag"),data(a,"bytes"))
            2->CitizenSigningPayload.binaryPrefix(fields.getInt("op_tag"))
            3->CitizenSigningPayload.roleAccess(fields.getString("cid_number"),hex(fields.getString("institution_code")),fields.getInt("kind"),hex(fields.getString("signer_public_key")),fields.getString("timestamp").toULong(),hex(fields.getString("nonce")))
            5->CitizenSigningPayload.scaleString(String(data(a,"bytes"),Charsets.UTF_8))
            6->CitizenSigningPayload.u64Le(fields.getString("value").toULong())
            else->throw IllegalArgumentException("Unknown signing payload")
        }
    }
    private fun content(a:Map<*,*>):CitizenQrContent {
        val p=org.json.JSONObject(text(a,"input"));return when(p.getInt("kind")){
            1->CitizenQrContent.signRequest(p.getInt("action"),p.optString("signer_account_id").takeIf {it.isNotEmpty()&&it!="null"},hex(p.getString("review_payload")),p.getString("expires_at").toULong(),p.optString("request_id").takeIf {it.isNotEmpty()&&it!="null"},p.optString("request_id_prefix"))
            2->CitizenQrContent.signResponse(p.getString("request_id"),p.getString("expires_at").toULong(),p.getString("signer_account_id"),hex(p.getString("signature")),p.optString("current_account_id").takeIf {it.isNotEmpty()&&it!="null"},p.optString("current_account_signature").takeIf {it.isNotEmpty()&&it!="null"}?.let {hex(it)})
            3->CitizenQrContent.userContact(p.getString("cid_number"),p.getString("chain_id"),p.getString("genesis_hash"))
            4->CitizenQrContent.userTransfer(p.getString("request_id"),p.getString("expires_at").toULong(),p.getString("account_id"),p.getString("amount"),p.getString("symbol"),p.optString("memo"),p.getString("offbank_cid_number"))
            else->throw IllegalArgumentException("Unknown QR content")
        }
    }
    private fun json(value:org.json.JSONObject):Map<String,Any?> = value.keys().asSequence().associateWith {key->jsonValue(value.get(key))}
    private fun jsonValue(value:Any):Any? = when(value){org.json.JSONObject.NULL->null;is org.json.JSONObject->json(value);is org.json.JSONArray->(0 until value.length()).map {jsonValue(value.get(it))};else->value}
    private fun hex(value:String):ByteArray {require(value.startsWith("0x")&&value.length%2==0);return value.substring(2).chunked(2).map {it.toInt(16).toByte()}.toByteArray()}
    private fun ByteArray.toExecutionId(): String =
        "0x" + joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }
    private fun wire(value:Any?):Any? = when(value){
        null,Unit->null
        is String,is Boolean,is ByteArray,is Int,is Double->value
        is Long->value.toString()
        is CitizenU128->value.decimal
        is CitizenQrAuthorization->mapOf("reason" to wire(value.reason),"genesisHash" to value.genesisHash,"cidNumber" to value.cidNumber,"currentAccountId" to value.currentAccountId,"slot" to value.slot,"walletAccounts" to value.walletAccounts,"newAccountId" to value.newAccountId,"expiresAt" to value.expiresAt?.toString(),"materializedPayload" to value.materializedPayload)
        is Enum<*>->value.name.lowercase().split('_').mapIndexed {i,s->if(i==0)s else s.replaceFirstChar {it.uppercase()}}.joinToString("")
        is List<*>->value.map {wire(it)}
        is Map<*,*>->value.entries.associate {it.key.toString() to wire(it.value)}
        is CitizenSignature->value.bytes()
        is CitizenSigningOutcome -> SigningOutcomeMessage.encode(value)
        is CitizenExecution -> mapOf(
            "status" to wire(value.status),
            "block" to wire(value.block),
            "extrinsicIndex" to value.extrinsicIndex?.toString(),
            "reasonOrDispatchVariant" to value.reasonOrDispatchVariant.toString(),
            "palletIndex" to value.palletIndex?.toString(),
            "errorIndex" to value.errorIndex?.toString(),
        )
        is CitizenTransactionHistoryPage -> mapOf(
            "revision" to value.revision,
            "records" to value.records.map { wire(it) },
            "nextBeforeExecutionId" to value.nextBeforeExecutionId()?.toExecutionId(),
        )
        is CitizenTransactionHistoryRecord -> mapOf(
            "executionId" to value.executionId().toExecutionId(),
            "sourceAccountId" to value.sourceAccountId(),
            "callDataHash" to value.callDataHash(),
            "transactionHash" to value.transactionHash(),
            "status" to wire(value.status),
            "block" to wire(value.block),
            "execution" to wire(value.execution),
            "replacementHash" to value.replacementHash(),
            "createdAtMillis" to value.createdAtMillis,
            "updatedAtMillis" to value.updatedAtMillis,
            "poolRejectionReason" to value.poolRejectionReason,
        )
        // 只投影 Dart 所需的公开字段，SDK 管理自己的准备资源。
        is CitizenPreparedTransaction->mapOf(
            "preparationId" to value.preparationId,
            "sourceAccountId" to value.sourceAccountId(),
            "callDataHash" to value.callDataHash(),
            "bestBlock" to wire(value.bestBlock),
            "runtimeSpecNumber" to value.runtimeSpecNumber.toString(),
            "transactionFormatNumber" to value.transactionFormatNumber.toString(),
            "nonce" to value.nonce,
        )
        else->{
            val name=value.javaClass.simpleName
            require(name in setOf("CitizenBlockRef","CitizenChainSyncStatus","CitizenBlockHeader","CitizenBlockBody","CitizenRuntimeContext","CitizenChainState","CitizenCapabilityStatus","CitizenSdkCapabilities","CitizenAccountBalance","CitizenAccountNonce","CitizenFeeSnapshot","CitizenFeeEstimate","CitizenWalletAccount","CitizenWalletProfile","CitizenWalletStateAccount","CitizenWalletCleanupTargets","CitizenWalletDiagnostic","CitizenWalletState","ExternalSigningPending","CitizenTransactionExecutionCompleted","CitizenWalletInputValidation","CitizenQrDocument","SignRequest","SignResponse","AccountId","UserContact","UserTransfer","PayAccount","CitizenQrScanResult","CitizenQrPreview","CitizenQrSigned","CitizenQrAuthorization","Profile","Frame","CitizenQrImage","Completed","FinalizedSuccess","FinalizedFailed","PoolRejected")) {"Unknown SDK public value $name"}
            val getters=value.javaClass.methods.filter {Modifier.isPublic(it.modifiers)&&!it.isSynthetic&&it.parameterCount==0&&it.name!="getClass"&&it.returnType!=Void.TYPE&&(it.name.startsWith("get")||it.name.startsWith("is")||it.name in setOf("hash","accountId","parentHash","stateRoot","extrinsicsRoot","digest","extrinsics","metadata","database","masterAccountId","activeAccountId","accountIds","removedAccountIds","payloadHash","signature","signerAccountId","currentAccountId","currentAccountSignature","callDataHash","sourceAccountId","transactionHash","replacementHash","luminance","reviewPayload","currentAccountSignature"))}
            val map=getters.associate {m->val raw=if(m.name.startsWith("get"))m.name.substring(3) else m.name;val key=if(raw.take(2).all {it.isUpperCase()})raw else raw.replaceFirstChar {it.lowercase()};key to wire(m.invoke(value))}.toMutableMap();map["_type"]=name.replaceFirstChar {it.lowercase()};map
        }
    }
}
