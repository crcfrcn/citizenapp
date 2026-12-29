// 实现聊天媒体选择、有界探测及系统保护存储，保持原通道和资源生命周期。 / Realize chat media selection, bounded detection and system protection storage, and maintain the original channel and resource lifecycle.

package com.crcfrcn.citizenapp

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Matrix
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.UserManager
import android.provider.OpenableColumns
import android.system.Os
import android.system.ErrnoException
import android.system.OsConstants
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import java.util.HashMap
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.regex.Pattern

/** 公民聊天媒体平台操作。 / Operation of citizen chat media platform. */
class ChatMediaChannel : MethodChannel.MethodCallHandler, PluginRegistry.ActivityResultListener {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var worker: ExecutorService? = null
    private var channel: MethodChannel? = null
    private var applicationContext: Context? = null
    private var activity: Activity? = null
    private var pendingPicker: MethodChannel.Result? = null
    private class DocumentExport(
        val result: MethodChannel.Result,
        val write: (OutputStream) -> Unit,
        val failure: String,
    )

    private var pendingExport: DocumentExport? = null
    private var pendingMaxBytes: Long = 0L

    constructor(owner: Activity?, messenger: BinaryMessenger?) {
        activity = owner
        applicationContext = owner!!.applicationContext
        worker = Executors.newSingleThreadExecutor()
        worker!!.execute { clearStagedFiles(applicationContext) }
        channel = MethodChannel(messenger!!, CHANNEL)
        channel!!.setMethodCallHandler(this)
    }

    fun dispose() {
        failPendingPicker("picker_detached", "文件选择生命周期已结束")
        pendingExport?.result?.error("export_detached", "文件保存生命周期已结束", null)
        pendingExport = null
        channel!!.setMethodCallHandler(null)
        worker!!.shutdownNow()
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val method: String? = call.method
        when (java.util.Objects.requireNonNull(method)) {
            "pickFile" -> pickFile(call, result)
            "exportVoice" -> exportVoice(call, result)
            "exportChatTiming" -> exportChatTiming(call, result)
            "openFile" -> openFile(call, result)
            "probeVideo" -> probeVideo(call, result)
            else -> result.notImplemented()
        }
    }

    private fun openFile(call: MethodCall, result: MethodChannel.Result) {
        val current = activity
        val context = applicationContext
        val path = call.argument<String>("path")
        val mime = call.argument<String>("mime")
        if (current == null || context == null || path == null ||
            !path.startsWith("/") || path.length > 4096 || mime == null ||
            !MIME.matcher(mime).matches()
        ) {
            result.error("attachment_open_failed", "无法打开文件", null)
            return
        }
        try {
            val source = File(path).canonicalFile
            val root = File(context.noBackupFilesDir.canonicalFile, "chat_data")
            require(source.path.startsWith(root.path + File.separator) && source.isFile &&
                source.relativeTo(root).path.split(File.separatorChar).contains("attachments"))
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.chat.files", source)
            current.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
            result.success(null)
        } catch (error: Exception) {
            result.error("attachment_open_failed", "无法打开文件", null)
        }
    }

    private fun probeVideo(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val current = worker
        if (path == null || current == null) {
            result.error("invalid_video", "视频探测参数无效", null)
            return
        }
        current.execute {
            try {
                val value = probeVideo(path)
                mainHandler.post { result.success(value) }
            } catch (error: Exception) {
                // 路径和系统错误不返回Dart或日志，只保留可处理的固定失败。 / Paths and system errors do not return Dart or logs, and only retain fixed failures that can be handled.
                mainHandler.post { result.error("video_probe_failed", "无法读取视频媒体", null) }
            }
        }
    }

    private fun pickFile(call: MethodCall, result: MethodChannel.Result) {
        val value = call.argument<Any?>("max_bytes")
        if ((value !is Long && value !is Int) || (value as Number).toLong() <= 0L) {
            result.error("picker_invalid", "文件选择上限无效", null)
            return
        }
        if (pendingPicker != null || pendingExport != null) {
            result.error("picker_busy", "已有文件选择正在进行", null)
            return
        }
        val current = activity
        if (current == null || applicationContext == null || worker == null) {
            result.error("picker_unavailable", "文件选择页面不可用", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
        pendingPicker = result
        pendingMaxBytes = (value as Number).toLong()
        try {
            current.startActivityForResult(intent, PICK_FILE_REQUEST)
        } catch (error: RuntimeException) {
            pendingPicker = null
            result.error("picker_unavailable", "无法打开系统文件选择", null)
        }
    }

    private fun exportVoice(call: MethodCall, result: MethodChannel.Result) {
        val context = applicationContext
        if (activity == null || context == null || pendingPicker != null || pendingExport != null) {
            result.error("export_unavailable", "文件保存页面不可用", null)
            return
        }
        val path = call.argument<String>("path")
        val mime = call.argument<String>("mime")
        val source = try {
            require(path != null && path.startsWith("/") && path.length <= 4096)
            require(mime != null && mime.startsWith("audio/") && MIME.matcher(mime).matches())
            val root = File(context.noBackupFilesDir.canonicalFile, "chat_data")
            File(path).canonicalFile.also {
                require(it.path.startsWith(root.path + File.separator) && it.isFile)
            }
        } catch (error: Exception) {
            result.error("export_invalid", "原语音文件不可读", null)
            return
        }
        exportDocument(result, mime!!, source.name, failure = "无法写入原语音") { output ->
            source.inputStream().use { input -> input.copyTo(output) }
        }
    }

    private fun exportChatTiming(call: MethodCall, result: MethodChannel.Result) {
        val bytes = call.arguments as? ByteArray
        if (bytes == null || bytes.isEmpty() || bytes.size > 512 * 1024) {
            result.error("export_invalid", "诊断报告无效", null)
            return
        }
        // 诊断导出只接受报告字节，不读取磁盘路径。
        exportDocument(result, "text/plain", "citizenapp-chat-diagnostics.txt", localOnly = true,
            failure = "无法写入诊断报告") { it.write(bytes) }
    }

    private fun exportDocument(
        result: MethodChannel.Result,
        mime: String,
        name: String,
        localOnly: Boolean = false,
        failure: String,
        write: (OutputStream) -> Unit,
    ) {
        val current = activity
        if (current == null || pendingPicker != null || pendingExport != null) {
            result.error("export_unavailable", "文件保存页面不可用", null)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(mime)
            .putExtra(Intent.EXTRA_TITLE, name)
        if (localOnly) intent.putExtra(Intent.EXTRA_LOCAL_ONLY, true)
        pendingExport = DocumentExport(result, write, failure)
        try {
            current.startActivityForResult(intent, EXPORT_VOICE_REQUEST)
        } catch (error: RuntimeException) {
            pendingExport = null
            result.error("export_unavailable", "无法打开系统文件保存", null)
        }
    }

    private fun completeExport(resultCode: Int, uri: Uri?) {
        val request = pendingExport ?: return
        if (resultCode != Activity.RESULT_OK) {
            pendingExport = null
            request.result.success(false)
            return
        }
        val context = applicationContext
        val current = worker
        if (uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT || context == null || current == null) {
            pendingExport = null
            request.result.error("export_invalid", "系统没有返回可写入位置", null)
            return
        }
        current.execute {
            val saved = try {
                val output = context.contentResolver.openOutputStream(uri, "wt")
                    ?: throw IOException("missing output")
                output.use(request.write)
                true
            } catch (error: Exception) {
                false
            }
            mainHandler.post {
                if (pendingExport !== request) return@post
                pendingExport = null
                if (saved) request.result.success(true)
                else request.result.error("export_copy_failed", request.failure, null)
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == EXPORT_VOICE_REQUEST) {
            completeExport(resultCode, data?.data)
            return true
        }
        if (requestCode != PICK_FILE_REQUEST) return false
        val pending = pendingPicker ?: return true
        if (resultCode != Activity.RESULT_OK) {
            pendingPicker = null
            pending.success(null)
            return true
        }
        val uri = data?.data
        val context = applicationContext
        val current = worker
        if (uri == null || context == null || current == null) {
            pendingPicker = null
            pending.error("picker_invalid", "系统没有返回可读取文件", null)
            return true
        }
        val maxBytes = pendingMaxBytes
        current.execute {
            var staged: Map<String, Any>? = null
            try {
                staged = stageSelectedFile(context, uri, maxBytes)
                val value = staged
                mainHandler.post { finishPicker(pending, value, null, null) }
            } catch (error: Exception) {
                deleteStaged(staged)
                mainHandler.post { finishPicker(pending, null, "picker_copy_failed", "无法读取所选文件") }
            }
        }
        return true
    }

    private fun finishPicker(
        expected: MethodChannel.Result,
        value: Map<String, Any>?,
        code: String?,
        message: String?,
    ) {
        if (pendingPicker !== expected) {
            deleteStaged(value)
            return
        }
        pendingPicker = null
        if (code == null) expected.success(value)
        else expected.error(code, message, null)
    }

    private fun failPendingPicker(code: String, message: String) {
        val pending = pendingPicker
        pendingPicker = null
        if (pending != null) pending.error(code, message, null)
    }

    companion object {
        private const val CHANNEL = "citizenapp/chat/media"
        private const val PICK_FILE_REQUEST = 41702
        private const val EXPORT_VOICE_REQUEST = 41703
        private const val THUMBNAIL_EDGE = 64
        private const val MAX_THUMBNAIL_BYTES = 256 * 1024
        private val MIME = Pattern.compile("^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$")

        @JvmStatic
        @Throws(IOException::class)
        private fun stageSelectedFile(context: Context, uri: Uri, maxBytes: Long): Map<String, Any> {
            if (!ContentResolver.SCHEME_CONTENT.equals(uri.scheme)) throw IOException("unsupported uri")
            val resolver = context.contentResolver
            var fileName: String? = null
            var reportedSize: Long? = null
            resolver.query(
                uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null,
            ).use { cursor ->
                if (cursor != null && cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) fileName = cursor.getString(nameIndex)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) reportedSize = cursor.getLong(sizeIndex)
                }
            }
            val measuredSize = reportedSize
            if (measuredSize != null && (measuredSize < 0L || measuredSize > maxBytes)) {
                throw IOException("file too large")
            }
            val safeName = safeFileName(fileName)
            var mime = resolver.getType(uri)
            if (mime != null) mime = mime.lowercase(Locale.ROOT)
            if (mime == null || !MIME.matcher(mime).matches()) {
                val extension = extension(safeName)
                val inferred = if (extension.isEmpty()) null
                    else MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension.substring(1))
                mime = if (inferred == null) "application/octet-stream" else inferred.lowercase(Locale.ROOT)
            }
            val directory = File(context.cacheDir, "chat_picker")
            if ((!directory.isDirectory && !directory.mkdirs()) ||
                !directory.canonicalPath.startsWith(context.cacheDir.canonicalPath + File.separator)) {
                throw IOException("invalid cache directory")
            }
            val destination = File(directory, UUID.randomUUID().toString().lowercase(Locale.ROOT) + extension(safeName))
            if (!destination.canonicalFile.parentFile!!.equals(directory.canonicalFile)) {
                throw IOException("invalid destination")
            }
            var total = 0L
            try {
                resolver.openInputStream(uri).use { input ->
                    FileOutputStream(destination, false).use { output ->
                        if (input == null) throw IOException("missing input")
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val count = input.read(buffer)
                            if (count == -1) break
                            if (Thread.currentThread().isInterrupted || total + count > maxBytes) {
                                throw IOException("copy interrupted or too large")
                            }
                            output.write(buffer, 0, count)
                            total += count
                        }
                        output.flush()
                        output.fd.sync()
                    }
                }
            } catch (error: IOException) {
                destination.delete()
                throw error
            }
            val value = HashMap<String, Any>()
            value["path"] = destination.canonicalPath
            value["file_name"] = safeName
            value["mime"] = mime
            return value
        }

        @JvmStatic
        private fun safeFileName(source: String?): String {
            // 与Java String.trim一致，只裁剪U+0020及以下字符。 / Consistent with Java String.trim, only cut U+0020 and below characters.
            var value = source?.trim { it <= '\u0020' }
                ?.replace(Regex("/"), "_")?.replace(Regex("\\\\"), "_") ?: ""
            val clean = StringBuilder()
            value.codePoints().filter { point -> point >= 32 && point != 127 }.forEach { point ->
                clean.appendCodePoint(point)
            }
            value = clean.toString()
            if (value.isEmpty() || value.toByteArray(StandardCharsets.UTF_8).size > 255) {
                value = "attachment" + extension(value)
            }
            return value
        }

        @JvmStatic
        private fun extension(fileName: String): String {
            val dot = fileName.lastIndexOf('.')
            if (dot <= 0 || dot == fileName.length - 1) return ""
            val value = fileName.substring(dot).lowercase(Locale.ROOT)
            return if (Pattern.matches("\\.[a-z0-9]{1,16}", value)) value else ""
        }

        @JvmStatic
        private fun deleteStaged(value: Map<String, Any>?) {
            if (value == null || value["path"] !is String) return
            File(value["path"] as String).delete()
        }

        @JvmStatic
        private fun clearStagedFiles(context: Context?) {
            if (context == null) return
            try {
                val directory = File(context.cacheDir.canonicalFile, "chat_picker")
                if (!directory.canonicalFile.equals(directory.absoluteFile)) return
                val canonical = directory.canonicalFile
                val children = directory.listFiles() ?: return
                for (child in children) {
                    if (child.isFile && child.canonicalFile.parentFile!!.equals(canonical)) child.delete()
                }
            } catch (ignored: IOException) {
                // 临时目录清扫失败不得扩大删除范围；本轮选择仍使用随机新文件名。 / If the temporary directory cleaning fails, the scope of deletion shall not be expanded; the random new file name will still be used in this round of selection.
            }
        }

        @JvmStatic
        @Throws(IOException::class)
        private fun probeVideo(path: String): Map<String, Any> {
            if (path.length > 4096 || path.indexOf('\u0000') >= 0) throw IOException("invalid path")
            val file = File(path)
            if (!file.isAbsolute || !file.isFile) throw IOException("unreadable file")
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(file.canonicalPath)
                val sourceWidth = positiveMetadata(retriever, MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                val sourceHeight = positiveMetadata(retriever, MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                val duration = positiveMetadata(retriever, MediaMetadataRetriever.METADATA_KEY_DURATION)
                val rotation = positiveOrZeroMetadata(retriever, MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                val swapsAxes = rotation != null && (rotation == 90 || rotation == 270)
                val value = HashMap<String, Any>()
                if (sourceWidth != null && sourceHeight != null) {
                    value["width"] = if (swapsAxes) sourceHeight else sourceWidth
                    value["height"] = if (swapsAxes) sourceWidth else sourceHeight
                    val thumbnail = thumbnail(retriever, sourceWidth, sourceHeight, rotation ?: 0)
                    if (thumbnail != null) value["thumbnail_bytes"] = thumbnail
                }
                if (duration != null) value["duration_ms"] = duration
                return value
            } finally {
                retriever.release()
            }
        }

        @JvmStatic
        private fun positiveMetadata(retriever: MediaMetadataRetriever, key: Int): Int? {
            val value = integerMetadata(retriever, key)
            return if (value != null && value > 0) value else null
        }

        @JvmStatic
        private fun positiveOrZeroMetadata(retriever: MediaMetadataRetriever, key: Int): Int? {
            val value = integerMetadata(retriever, key)
            return if (value != null && value >= 0) value else null
        }

        @JvmStatic
        private fun integerMetadata(retriever: MediaMetadataRetriever, key: Int): Int? {
            val raw = retriever.extractMetadata(key) ?: return null
            return try {
                val value = java.lang.Long.parseLong(raw)
                if (value <= Int.MAX_VALUE.toLong()) value.toInt() else null
            } catch (ignored: NumberFormatException) {
                null
            }
        }

        @JvmStatic
        private fun thumbnail(retriever: MediaMetadataRetriever, width: Int, height: Int, rotation: Int): ByteArray? {
            // API 27以前只能先解码整帧；为避免4K/8K媒体放大内存，宁可不产生blurhash。 / Before API 27, you can only decode the whole frame first; in order to avoid 4K/8K media amplification of memory, it is better not to generate blurhash.
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O_MR1 || width <= 0 || height <= 0) return null
            val scale = java.lang.Math.min(1.0, THUMBNAIL_EDGE.toDouble() / java.lang.Math.max(width, height))
            val targetWidth = java.lang.Math.max(1, java.lang.Math.round(width * scale).toInt())
            val targetHeight = java.lang.Math.max(1, java.lang.Math.round(height * scale).toInt())
            var frame: Bitmap = retriever.getScaledFrameAtTime(
                0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, targetWidth, targetHeight,
            ) ?: return null
            try {
                if (rotation == 90 || rotation == 180 || rotation == 270) {
                    val matrix = Matrix()
                    matrix.postRotate(rotation.toFloat())
                    val rotated = Bitmap.createBitmap(frame, 0, 0, frame.width, frame.height, matrix, true)
                    if (rotated !== frame) {
                        frame.recycle()
                        frame = rotated
                    }
                }
                val output = ByteArrayOutputStream()
                if (!frame.compress(Bitmap.CompressFormat.JPEG, 60, output)) return null
                val bytes = output.toByteArray()
                return if (bytes.size > 0 && bytes.size <= MAX_THUMBNAIL_BYTES) bytes else null
            } finally {
                frame.recycle()
            }
        }
    }
}

class ChatFileProvider : FileProvider()

/** 聊天数据库与MLS的独立系统保护目录。 / Chat database and independent system protection directory of MLS. */
class ChatStorageChannel {
    private val applicationContext: Context?
    private val securityChannel: MethodChannel

    constructor(context: Context?, messenger: BinaryMessenger?) {
        applicationContext = context!!.applicationContext
        val currentMessenger = messenger!!
        securityChannel = MethodChannel(
            currentMessenger, "citizenapp/chat/storage", StandardMethodCodec.INSTANCE,
            currentMessenger.makeBackgroundTaskQueue(),
        )
        securityChannel.setMethodCallHandler { call, result ->
            val method: String? = call.method
            when (method) {
                "eraseMlsStorage" -> {
                    try { eraseMlsStorage(call); result.success(null) }
                    catch (error: Exception) { result.error("mls_storage_unavailable", "MLS安全存储清理失败", null) }
                }
                "prepareDataStorage" -> {
                    try { result.success(prepareDataStorage(call.argument<String>("scope"), call.argument<String>("lease"))) }
                    catch (error: Exception) { result.error("data_storage_unavailable", "聊天系统保护存储不可用", null) }
                }
                "prepareMlsStorage" -> {
                    try { result.success(prepareMlsStorage(call)) }
                    catch (error: Exception) { result.error("mls_storage_unavailable", "MLS安全存储不可用", null) }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() { securityChannel.setMethodCallHandler(null) }

    /** 聊天所属CE非备份目录；权限、路径和每个现有侧文件均回读。 / The CE non-backup directory to which the chat belongs; permissions, paths and each existing side file are read back. */
    @Throws(Exception::class)
    private fun prepareDataStorage(scope: String?, lease: String?): String {
        if (scope != "tree" && scope != "root" && scope != "database") throw IOException("invalid storage scope")
        val context = applicationContext
        if (context == null || context.isDeviceProtectedStorage) throw IOException("storage unavailable")
        val users = context.getSystemService(Context.USER_SERVICE) as UserManager?
        if (users == null || !users.isUserUnlocked) throw IOException("storage locked")
        val root = File(context.noBackupFilesDir.canonicalFile, "chat_data")
        if (!root.exists() && !root.mkdir() && !root.isDirectory) throw IOException("mkdir failed")
        if (!root.isDirectory) throw IOException("not directory")
        protectOwnedData(root, recursive = scope == "tree", expectedDirectory = true)
        if (scope == "database") {
            // Isar 3.3.2 在同目录使用数据文件和锁文件。
            protectOwnedData(File(root, "chat.isar"), recursive = false, expectedDirectory = false)
            val lock = File(root, "chat.isar.lock")
            try {
                Os.lstat(lock.absolutePath)
                protectOwnedData(lock, recursive = false, expectedDirectory = false)
            } catch (error: ErrnoException) {
                if (error.errno != OsConstants.ENOENT) throw error
            }
        }
        if (lease != null) {
            if (scope != "root" || !lease.matches(Regex("""\.chat_user_[0-9a-f]{64}\.mutation_lease"""))) throw IOException("invalid lease")
            protectOwnedData(File(root, lease), recursive = false, expectedDirectory = false)
        }
        return root.canonicalPath
    }

    /** 只删除聊天自有目录，不读取或清空宿主安全存储。 / Only delete the chat's own directory, do not read or empty the host's secure storage. */
    @Throws(Exception::class)
    private fun eraseMlsStorage(call: MethodCall) {
        val context = applicationContext
        if (context == null || context.isDeviceProtectedStorage) throw IOException("storage unavailable")
        val users = context.getSystemService(Context.USER_SERVICE) as UserManager?
        if (users == null || !users.isUserUnlocked) throw IOException("storage locked")
        var target = File(context.noBackupFilesDir.canonicalFile, "chat_mls")
        if (call.hasArgument("user_id")) {
            val user = call.argument<String>("user_id")
            if (user == null || user.trim { it <= '\u0020' }.isEmpty() || user.contains(":")) {
                throw IOException("invalid owner")
            }
            val bytes = user.toByteArray(StandardCharsets.UTF_8)
            if (bytes.size > 120) throw IOException("invalid owner length")
            val name = StringBuilder()
            for (value in bytes) name.append(String.format(Locale.ROOT, "%02x", value.toInt() and 255))
            target = File(target, name.toString())
        }
        eraseOwnedMlsDirectory(target)
    }

    /** 默认凭据加密非备份区域；不创建KeyStore包装钥，不要求逐次生物识别。 / Default credentials encrypt non-backup areas; do not create KeyStore packaging keys, and do not require one-by-one biometric identification. */
    @Throws(Exception::class)
    private fun prepareMlsStorage(call: MethodCall): Map<String, Any> {
        val context = applicationContext
        if (context == null || context.isDeviceProtectedStorage) throw IOException("storage unavailable")
        val users = context.getSystemService(Context.USER_SERVICE) as UserManager?
        if (users == null || !users.isUserUnlocked) throw IOException("storage locked")
        val user = call.argument<String>("user_id")
        if (user == null || user.trim { it <= '\u0020' }.isEmpty() || user.contains(":")) {
            throw IOException("invalid owner")
        }
        val bytes = user.toByteArray(StandardCharsets.UTF_8)
        if (bytes.size > 120) throw IOException("invalid owner length")
        val name = StringBuilder()
        for (value in bytes) name.append(String.format(Locale.ROOT, "%02x", value.toInt() and 255))
        // 规范系统提供的容器别名；聊天子目录仍须逐项拒绝符号链接。 / Standardize the container alias provided by the system; chat subdirectories must still reject symbolic links one by one.
        val root = File(context.noBackupFilesDir.canonicalFile, "chat_mls")
        val target = File(root, name.toString())
        for (directory in arrayOf(root, target)) {
            if (!directory.canonicalPath.equals(directory.absolutePath)) throw IOException("symlink")
            if (!directory.exists() && !directory.mkdir() && !directory.isDirectory) throw IOException("mkdir failed")
            if (!directory.isDirectory) throw IOException("not directory")
            Os.chmod(directory.absolutePath, 0b111000000)
            if ((Os.stat(directory.absolutePath).st_mode and 0b111111111) != 0b111000000) {
                throw IOException("permissions failed")
            }
        }
        val result = HashMap<String, Any>()
        // 平台只交付保护目录，身份首次准备由原生持久状态决定。 / The platform only delivers the protected directory, and the identity is determined by the native persistent state for the first time.
        result["path"] = target.canonicalPath
        return result
    }

    companion object {
        // Kotlin的模块内可见性代替Java包内可见性，JVM名称和静态调用形式保持。 / Kotlin's in-module visibility replaces Java package visibility, and the JVM name and static call form are maintained.
        @JvmStatic
        @JvmName("protectOwnedTree")
        @Throws(Exception::class)
        internal fun protectOwnedTree(file: File) {
            protectOwnedData(file, recursive = true)
        }

        @Throws(Exception::class)
        private fun protectOwnedData(file: File, recursive: Boolean, expectedDirectory: Boolean? = null) {
            val mode = Os.lstat(file.absolutePath).st_mode
            if (OsConstants.S_ISLNK(mode) || !file.canonicalPath.equals(file.absolutePath)) throw IOException("symlink")
            val directory = OsConstants.S_ISDIR(mode)
            if ((!directory && !OsConstants.S_ISREG(mode)) ||
                (expectedDirectory != null && directory != expectedDirectory)) throw IOException("invalid file")
            val permissions = if (directory) 0b111000000 else 0b110000000
            Os.chmod(file.absolutePath, permissions)
            if ((Os.stat(file.absolutePath).st_mode and 0b111111111) != permissions) {
                throw IOException("permissions failed")
            }
            if (recursive && directory) {
                val entries = file.listFiles() ?: throw IOException("list failed")
                for (entry in entries) protectOwnedTree(entry)
            }
        }

        @JvmStatic
        @Throws(IOException::class)
        private fun eraseOwnedMlsDirectory(directory: File) {
            if (!directory.canonicalPath.equals(directory.absolutePath)) throw IOException("symlink")
            if (!directory.exists()) return
            if (directory.isDirectory) {
                val entries = directory.listFiles() ?: throw IOException("list failed")
                for (entry in entries) eraseOwnedMlsDirectory(entry)
            }
            if (!directory.delete() || directory.exists()) throw IOException("erase failed")
        }
    }
}
