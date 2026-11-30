// 承载Android应用并桥接推送、权限、受保护记录及钱包回跳和后台擦除。 / Carry Android applications and bridge push, permissions, protected records and wallet bounce and background erasure.

package com.crcfrcn.citizenapp

import org.citizen.sdk.CitizenSdkPlugin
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
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import android.view.WindowManager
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

class MainActivity : FlutterFragmentActivity() {
    private val securityChannelName = "citizenapp/security"
    private val updateChannelName = "citizenapp/update"
    private val permissionsChannelName = "citizenapp/permissions"
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var networkGeneration = 0
    private var chatMediaChannel: ChatMediaChannel? = null
    private var chatStorageChannel: ChatStorageChannel? = null
    private var squareMediaChannel: SquareMediaChannel? = null
    private val notificationPermissionRequestCode = 170517
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private var launchPending = true
    private var launchChannel: MethodChannel? = null
    private var launchWaiter: MethodChannel.Result? = null
    private val finishLaunchWithoutSplash = Runnable { finishLaunchHandoff() }
    private val launchDisplayListener = object : FlutterUiDisplayListener {
        override fun onFlutterUiDisplayed() {
            if (!launchPending) return
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
                finishLaunchHandoff()
            } else {
                // 没有系统启动层时不会回调退场；只在首帧已显示后限时释放等待。 / When there is no system startup layer, it will not call back and exit; only release and wait for a limited time after the first frame has been displayed.
                window.decorView.postDelayed(finishLaunchWithoutSplash, 300)
            }
        }

        override fun onFlutterUiNoLongerDisplayed() = Unit
    }

    companion object {
        // 与 Cloudflare Worker FCM payload 的 android.notification.channel_id 一致。 / Consistent with android.notification.channel_id of Cloudflare Worker FCM payload.
        private const val SQUARE_POST_CHANNEL_ID = "square_posts"
        private const val CHAT_NOTIFICATION_CHANNEL_ID = "chat_messages"
        private const val CHAT_NOTIFICATION_METHOD_CHANNEL = "citizenapp/chat_notifications"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { view ->
                view.remove()
                finishLaunchHandoff()
            }
        }
    }

    private fun finishLaunchHandoff() {
        if (!launchPending) return
        launchPending = false
        window.decorView.removeCallbacks(finishLaunchWithoutSplash)
        val waiter = launchWaiter
        launchWaiter = null
        waiter?.success(null)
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
        flutterEngine.renderer.addIsDisplayingFlutterUiListener(launchDisplayListener)
        launchChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/launch").apply {
            setMethodCallHandler { call, result ->
                when {
                    call.method != "awaitHandoff" -> result.notImplemented()
                    !launchPending -> result.success(null)
                    launchWaiter == null -> launchWaiter = result
                    else -> result.error("launch_pending", "启动交接已有等待者", null)
                }
            }
        }
        chatMediaChannel = ChatMediaChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        chatStorageChannel = ChatStorageChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        // 钱包SDK仅保存授权会话；密文在应用私有区，AES密钥只留Android Keystore。 / The wallet SDK only saves the authorization session; the cryptic text is in the private area of the application, and the AES key is only left in Android Keystore.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "citizenapp/metamask")
            .setMethodCallHandler { call, result ->
                try {
                    if (call.method == "hold" || call.method == "release") {
                        val orderId = requireNotNull(call.argument<String>("order_id"))
                        require(Regex("^top_[0-9a-f]{32}$").matches(orderId))
                        if (call.method == "hold") {
                            TopupHandshakeService.hold(applicationContext, orderId, result)
                        } else {
                            TopupHandshakeService.release(orderId)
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

        if (!flutterEngine.plugins.has(CitizenSdkPlugin::class.java)) flutterEngine.plugins.add(CitizenSdkPlugin())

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
        ensureChatNotificationChannel()

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHAT_NOTIFICATION_METHOD_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "showChatNotification" -> {
                    val conversationId = call.argument<String>("conversationId")
                        ?.takeIf { it.isNotBlank() }
                    val envelopeId = call.argument<String>("envelopeId")
                        ?.takeIf { it.isNotBlank() }
                    if (conversationId == null || envelopeId == null) {
                        result.error("INVALID_NOTIFICATION_TAG", "聊天通知缺少会话标识", null)
                        return@setMethodCallHandler
                    }
                    showChatNotification(conversationId, envelopeId)
                    result.success(null)
                }
                "clearConversationNotifications" -> {
                    val conversationId = call.argument<String>("conversationId")
                        ?.takeIf { it.isNotBlank() }
                    if (conversationId == null) {
                        result.error("INVALID_CONVERSATION_ID", "聊天通知缺少会话标识", null)
                        return@setMethodCallHandler
                    }
                    clearChatNotifications(conversationId)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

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
        flutterEngine.renderer.removeIsDisplayingFlutterUiListener(launchDisplayListener)
        launchChannel?.setMethodCallHandler(null)
        launchChannel = null
        finishLaunchHandoff()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (chatMediaChannel?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
    override fun onDestroy() {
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

    /// 聊天消息独立使用高优先级渠道；用户可以在系统设置中单独关闭，App 不绕过该选择。 / Chat messages use high-priority channels independently; users can turn them off separately in the system settings, and the App does not bypass this selection.
    private fun ensureChatNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHAT_NOTIFICATION_CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHAT_NOTIFICATION_CHANNEL_ID,
            "聊天消息",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "收到新的端到端加密消息时通知"
            enableVibration(true)
        }
        manager.createNotificationChannel(channel)
    }

    /// FCM 前台消息不会自动弹出通知；这里只展示固定无正文文案，不接收聊天内容。 / FCM front-end messages will not automatically pop up notifications; only fixed textless copy is displayed here, and chat content is not received.
    private fun showChatNotification(conversationId: String, envelopeId: String) {
        if (!isNotificationPermissionGranted()) return
        val tag = "$conversationId|$envelopeId"
        val openApp = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            tag.hashCode(),
            openApp,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, CHAT_NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("公民")
            .setContentText("你有一条新消息")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()
        NotificationManagerCompat.from(this).notify(tag, 1, notification)
    }

    /// 只清除目标会话的聊天通知；tag 前缀使用既有 conversation_id，禁止 cancelAll / Only clear the chat notification of the target session; the tag prefix uses the existing conversation_id, and cancelAll is prohibited.
    /// 误删其它聊天、广场或系统通知。 / Accidentaly delete other chats, squares or system notifications.
    private fun clearChatNotifications(conversationId: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val prefix = "$conversationId|"
        manager.activeNotifications
            .filter { notification ->
                notification.tag?.startsWith(prefix) == true &&
                    (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                        notification.notification.channelId == CHAT_NOTIFICATION_CHANNEL_ID)
            }
            .forEach { notification -> manager.cancel(notification.tag, notification.id) }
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
        private const val MAX_MILLIS = 170_000L
        private val leases = mutableMapOf<String, MethodChannel.Result?>()
        private var running: TopupHandshakeService? = null
        private var starting = false

        // Flutter 通道和 Service 生命周期均在主线程。只有 startForeground 成功后确认就绪。 / Flutter channel and Service lifecycle are both in the main thread. Only startForeground is confirmed to be ready after success.
        fun hold(context: Context, orderId: String, result: MethodChannel.Result) {
            if (leases.containsKey(orderId)) {
                result.success(running != null)
                return
            }
            if (running != null) {
                leases[orderId] = null
                result.success(true)
                return
            }
            leases[orderId] = result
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

        fun release(orderId: String) {
            leases.remove(orderId)?.success(false)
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
