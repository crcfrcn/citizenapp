// 广场媒体、视频硬件转码及MP4处理。 / Square media, video hardware transcoding and MP4 processing.

package com.crcfrcn.citizenapp

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.StatFs
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import android.widget.MediaController
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.effect.Presentation
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.EncoderSelector
import androidx.media3.transformer.EncoderUtil
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.platform.PlatformViewRegistry
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// 提供广场受保护临时媒体、范围读取及原生播放和转码通道。 / Provide protected temporary media, range reading and native playback and transcoding channels in the square.




// 历史媒体的本机安全读取顶，统一1024进制；会员成品额度仍由服务端交付。 / The local secure reading top of historical media is unified in 1024 decimal system; the quota of finished members is still delivered by the server.
private const val MAX_MEDIA_BYTES = 3L * 1024 * 1024 * 1024

/** 公民广场媒体原生入口；通道字段统一使用 snake_case。 / The native entrance of the citizen square media; the channel field uses snake_case uniformly. */
class SquareMediaChannel(
    messenger: BinaryMessenger,
    context: Context,
    registry: PlatformViewRegistry? = null,
) {
    private val transcoder = SquareVideoTranscoder(context.applicationContext)
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val storageContext = context.applicationContext
    private var playbackInitializationFailed = false
    private val players = mutableMapOf<Int, SquarePlayer>()

    init {
        synchronized(playbackFiles) {
            try {
                playbackDirectory()
            } catch (_: Exception) {
                playbackInitializationFailed = true
            }
        }
        registry?.registerViewFactory("citizenapp/square_video", SquarePlayerFactory(channel, players))
        channel.setMethodCallHandler(::handle)
    }

    fun dispose() {
        transcoder.cancel()
        players.values.toList().forEach { it.dispose() }
        channel.setMethodCallHandler(null)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pause_playback", "dispose_playback" -> {
                val id = call.argument<Number>("player_id")?.toInt()
                if (call.method == "pause_playback") players[id]?.pause()
                else players[id]?.dispose()
                result.success(null)
            }
            "capabilities" -> result.success(transcoder.capabilities())
            "transcode_video" -> {
                try {
                    transcoder.transcode(SquareVideoRequest.from(call), result)
                } catch (error: Exception) {
                    result.error("square_media_invalid", error.message, null)
                }
            }
            "prepare_playback_file", "verify_playback_file", "delete_playback_file" -> {
                try {
                    synchronized(playbackFiles) {
                        require(!playbackInitializationFailed)
                        if (call.method == "prepare_playback_file") {
                            val size = call.requiredLong("byte_size")
                            require(size in 1..MAX_MEDIA_BYTES)
                            val root = playbackDirectory()
                            require(StatFs(root.path).availableBytes >= size + 1_048_576)
                            val file = File(root, "${UUID.randomUUID()}.mp4")
                            val fd = Os.open(file.path, OsConstants.O_CREAT or OsConstants.O_EXCL or
                                OsConstants.O_WRONLY or OsConstants.O_NOFOLLOW, 0x180)
                            Os.close(fd)
                            try {
                                checkFile(file, 0)
                                playbackFiles.add(file.path)
                            } catch (error: Exception) {
                                require(file.delete() && stat(file) == null)
                                throw error
                            }
                            result.success(file.path)
                        } else {
                            val file = ownedFile(call.requiredString("output_path"))
                            if (call.method == "verify_playback_file") {
                                val size = call.requiredLong("byte_size")
                                require(size in 1..MAX_MEDIA_BYTES)
                                checkFile(file, size)
                            } else {
                                if (stat(file) != null) {
                                    checkFile(file, null)
                                    require(file.delete())
                                }
                                require(stat(file) == null)
                                playbackFiles.remove(file.path)
                            }
                            result.success(null)
                        }
                    }
                } catch (_: Exception) {
                    result.error("square_media_playback_failed", "本地播放文件保护、空间或清理检查失败", null)
                }
            }
            "cancel_video" -> {
                transcoder.cancel()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        const val CHANNEL_NAME = "citizenapp/square_media"
        private var playbackRoot: File? = null
        private val playbackFiles = mutableSetOf<String>()

        private fun stat(file: File): android.system.StructStat? = try {
            Os.lstat(file.path)
        } catch (error: ErrnoException) {
            if (error.errno == OsConstants.ENOENT) null else throw error
        }

        private fun checkFile(file: File, size: Long?) {
            val info = requireNotNull(stat(file))
            require(OsConstants.S_ISREG(info.st_mode) && info.st_uid == Process.myUid())
            require(info.st_mode and 0x1ff == 0x180 && file.canonicalPath == file.path)
            if (size != null) require(info.st_size == size)
        }
    }

    // 只使用凭据保护的私有缓存，不创建任何用途密钥或读取钱包存储。 / Only use credentials to protect the private cache, do not create any purpose key or read the wallet storage.
    private fun playbackDirectory(): File {
        require(!storageContext.isDeviceProtectedStorage)
        playbackRoot?.let { return it }
        val root = File(storageContext.cacheDir.canonicalFile, "square_video_playback")
        if (stat(root) == null) Os.mkdir(root.path, 0x1c0)
        val info = requireNotNull(stat(root))
        require(OsConstants.S_ISDIR(info.st_mode) && info.st_uid == Process.myUid())
        require(root.canonicalPath == root.path)
        Os.chmod(root.path, 0x1c0)
        require(requireNotNull(stat(root)).st_mode and 0x1ff == 0x1c0)
        // 首次使用只删除此命名空间中的崩溃残留；未知文件或链接使播放失败。 / Only delete the crash residue in this namespace when used for the first time; unknown files or links cause playback to fail.
        for (file in requireNotNull(root.listFiles())) {
            require(file.extension == "mp4")
            UUID.fromString(file.nameWithoutExtension)
            checkFile(file, null)
            require(file.delete() && stat(file) == null)
        }
        playbackRoot = root
        return root
    }

    private fun ownedFile(path: String): File {
        val root = playbackDirectory()
        val file = File(path)
        require(file.isAbsolute && file.parentFile == root && file.path == path)
        require(file.extension == "mp4" && playbackFiles.contains(path))
        UUID.fromString(file.nameWithoutExtension)
        return file
    }
}

data class SquareVideoRequest(
    val inputPath: String,
    val outputPath: String,
    val coverPath: String,
    val videoWidth: Int,
    val videoHeight: Int,
    val videoBitrate: Int,
    val videoPeakBitrate: Int,
    val audioBitrate: Int,
    val audioSampleRate: Int,
    val videoFrameRate: Int,
    val keyframeSecs: Int,
    val videoMaxSeconds: Int,
    val videoMaxBytes: Long,
    val coverDimension: Int,
    val coverQuality: Int,
    val coverBytes: Int,
) {
    init {
        require(inputPath.isNotBlank() && outputPath.isNotBlank() && coverPath.isNotBlank()) {
            "媒体路径不能为空"
        }
        require(videoWidth in 2..1920 && videoHeight in 2..1080) { "视频尺寸不合法" }
        require(videoBitrate > 0 && audioBitrate > 0 && videoPeakBitrate > 0) { "视频码率不合法" }
        require(audioSampleRate == 48_000) { "音频采样率必须为 48kHz" }
        require(videoFrameRate in 1..30 && keyframeSecs == 2) { "帧率或关键帧间隔不合法" }
        require(videoMaxSeconds in 1..10_800 && videoMaxBytes in 1..MAX_MEDIA_BYTES) { "视频上限不合法" }
        require(coverDimension in 2..720 && coverQuality in 1..100 && coverBytes in 1..512 * 1024) {
            "视频封面规则不合法"
        }
    }

    companion object {
        fun from(call: MethodCall): SquareVideoRequest = SquareVideoRequest(
            inputPath = call.requiredString("input_path"),
            outputPath = call.requiredString("output_path"),
            coverPath = call.requiredString("cover_path"),
            videoWidth = call.requiredInt("video_width"),
            videoHeight = call.requiredInt("video_height"),
            videoBitrate = call.requiredInt("video_bitrate"),
            videoPeakBitrate = call.requiredInt("video_peak_bitrate"),
            audioBitrate = call.requiredInt("audio_bitrate"),
            audioSampleRate = call.requiredInt("audio_sample_rate"),
            videoFrameRate = call.requiredInt("video_frame_rate"),
            keyframeSecs = call.requiredInt("keyframe_secs"),
            videoMaxSeconds = call.requiredInt("video_max_seconds"),
            videoMaxBytes = call.requiredLong("video_max_bytes"),
            coverDimension = call.requiredInt("cover_dimension"),
            coverQuality = call.requiredInt("cover_quality"),
            coverBytes = call.requiredInt("cover_bytes"),
        )
    }
}

private fun MethodCall.requiredString(key: String): String =
    argument<String>(key)?.takeIf { it.isNotBlank() }
        ?: throw IllegalArgumentException("$key 缺失")

private fun MethodCall.requiredInt(key: String): Int =
    (argument<Number>(key)?.toInt()) ?: throw IllegalArgumentException("$key 缺失")

private fun MethodCall.requiredLong(key: String): Long =
    (argument<Number>(key)?.toLong()) ?: throw IllegalArgumentException("$key 缺失")

/** 原生只读取App交付的有界字节；没有URL、Token或第二套会员规则。 / Natively only read the bounded bytes delivered by the App; there is no URL, Token or the second set of membership rules. */
@UnstableApi
internal class SquareRangeSource(
    private val total: Long,
    private val readRange: (Long, Int) -> ByteArray,
) : BaseDataSource(false) {
    private var position = 0L
    private var remaining = 0L
    private var block = ByteArray(0)
    private var cursor = 0
    private var opened = false
    @Volatile private var closed = false
    private var spec: DataSpec? = null
    override fun open(dataSpec: DataSpec): Long {
        require(total > 0 && dataSpec.position in 0..total)
        transferInitializing(dataSpec)
        position = dataSpec.position
        remaining = if (dataSpec.length == C.LENGTH_UNSET.toLong()) total - position
            else minOf(dataSpec.length, total-position)
        spec = dataSpec
        closed = false
        opened = true
        transferStarted(dataSpec)
        return remaining
    }
    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (closed) throw IOException("playback_cancelled")
        if (remaining == 0L) return C.RESULT_END_OF_INPUT
        if (cursor == block.size) {
            val count = minOf(524288L, remaining).toInt()
            block = readRange(position, count)
            cursor = 0
            if (closed || block.size != count) throw IOException("invalid_media_range")
        }
        val count = minOf(length, block.size-cursor)
        block.copyInto(buffer, offset, cursor, cursor+count)
        cursor += count
        position += count
        remaining -= count
        bytesTransferred(count)
        return count
    }
    override fun getUri(): Uri? = spec?.uri
    override fun close() {
        closed = true
        block = ByteArray(0)
        cursor = 0
        spec = null
        if (opened) { opened = false; transferEnded() }
    }
}

@UnstableApi
private class SquarePlayerFactory(private val channel: MethodChannel, private val players: MutableMap<Int,SquarePlayer>) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val values = args as Map<*, *>
        val id = (values["player_id"] as Number).toInt()
        players[id]?.dispose()
        return SquarePlayer(context, channel, id, (values["byte_size"] as Number).toLong(),players)
    }
}

@UnstableApi
private class SquarePlayer(context: Context, private val channel: MethodChannel, private val id: Int, private val total: Long, private val players: MutableMap<Int,SquarePlayer>) : PlatformView {
    private val main = Handler(Looper.getMainLooper())
    private val root = FrameLayout(context)
    private val surface = SurfaceView(context)
    private val controls = MediaController(context)
    @Volatile private var disposed = false
    private val pending = mutableSetOf<CountDownLatch>()
    private val source = SquareRangeSource(total, ::read)
    private val player = ExoPlayer.Builder(context).build()
    init {
        require(total in 1..MAX_MEDIA_BYTES && !players.containsKey(id))
        players[id] = this
        root.addView(surface, FrameLayout.LayoutParams(-1,-1))
        player.setVideoSurfaceView(surface)
        controls.setAnchorView(root)
        controls.setMediaPlayer(object : MediaController.MediaPlayerControl {
            override fun start() = player.play()
            override fun pause() = player.pause()
            override fun getDuration() = player.duration.coerceAtLeast(0).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
            override fun getCurrentPosition() = player.currentPosition.toInt()
            override fun seekTo(position: Int) = player.seekTo(position.toLong())
            override fun isPlaying() = player.isPlaying
            override fun getBufferPercentage() = player.bufferedPercentage
            override fun canPause() = true
            override fun canSeekBackward() = true
            override fun canSeekForward() = true
            override fun getAudioSessionId() = player.audioSessionId
        })
        root.setOnTouchListener { _, _ -> controls.show(); true }
        player.addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                player.pause()
                if (!disposed) channel.invokeMethod("playback_failed", mapOf("player_id" to id))
            }
        })
        player.setMediaSource(ProgressiveMediaSource.Factory { source }
            .createMediaSource(MediaItem.fromUri("citizenmedia://player/$id")))
        player.prepare()
        player.play()
    }
    private fun read(offset: Long, length: Int): ByteArray {
        if (disposed || Looper.myLooper() == Looper.getMainLooper()) throw IOException("playback_cancelled")
        val latch = CountDownLatch(1)
        var bytes: ByteArray? = null
        synchronized(pending) { if (disposed) throw IOException("playback_cancelled"); pending.add(latch) }
        main.post {
            if (disposed) latch.countDown()
            else channel.invokeMethod("read_range", mapOf("player_id" to id, "offset" to offset, "length" to length), object : MethodChannel.Result {
                override fun success(result: Any?) {
                    val values = result as? Map<*, *>
                    if (!disposed && (values?.get("offset") as? Number)?.toLong() == offset &&
                        (values["total"] as? Number)?.toLong() == total && values["content_type"] == "video/mp4") {
                        bytes = values["bytes"] as? ByteArray
                    }
                    latch.countDown()
                }
                override fun error(code: String, message: String?, details: Any?) = latch.countDown()
                override fun notImplemented() = latch.countDown()
            })
        }
        val completed = try {
            latch.await(35, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            throw InterruptedIOException("playback_cancelled")
        } finally {
            synchronized(pending) { pending.remove(latch) }
        }
        if (!completed || disposed) throw IOException("playback_cancelled")
        return bytes?.takeIf { it.size == length } ?: throw IOException("invalid_media_range")
    }
    fun pause() { player.pause() }
    override fun getView(): View = root
    override fun dispose() {
        if (disposed) return
        disposed = true
        synchronized(pending) { pending.forEach { it.countDown() }; pending.clear() }
        controls.hide()
        player.release()
        source.close()
        players.remove(id)
    }
}

// 通过Android媒体能力转码广场视频并输出符合规格的成品。 / Through the ability of Android media to transcode square videos and output finished products that meet the specifications.



/** Android 广场硬件 HEVC 转码器；API 29 以下统一失败关闭。 / Android Square Hardware HEVC Trander; API 29 and below fail to shut down. */
@OptIn(UnstableApi::class)
class SquareVideoTranscoder(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeTransformer: Transformer? = null
    private var activeResult: MethodChannel.Result? = null

    fun capabilities(): Map<String, Boolean> = mapOf(
        "can_encode_hevc" to hasHardwareCodec(encoder = true),
        "can_decode_hevc" to hasHardwareCodec(encoder = false),
    )

    fun cancel() {
        mainHandler.post {
            activeTransformer?.cancel()
            activeTransformer = null
            activeResult?.error("square_media_cancelled", "视频处理已取消", null)
            activeResult = null
        }
    }

    fun transcode(request: SquareVideoRequest, result: MethodChannel.Result) {
        check(Looper.myLooper() == Looper.getMainLooper()) { "视频转码必须从主线程启动" }
        check(activeTransformer == null) { "已有视频正在处理" }
        require(hasHardwareCodec(encoder = true) && hasHardwareCodec(encoder = false)) {
            "当前设备不具备硬件 HEVC 编解码能力"
        }
        val input = File(request.inputPath)
        val output = File(request.outputPath)
        val cover = File(request.coverPath)
        require(input.isFile && input.length() > 0) { "输入视频不存在" }
        require(output.canonicalPath != input.canonicalPath) { "禁止覆盖原始视频" }
        output.parentFile?.mkdirs()
        cover.parentFile?.mkdirs()
        output.delete()
        cover.delete()

        val source = inspectSource(input)
        require(source.videoSecs in 1..request.videoMaxSeconds) { "视频时长超出会员上限" }
        require(!source.isHdr) { "HDR/Dolby Vision 视频不允许发布，请先转为 SDR" }
        val target = fitVideo(source.pixelWidth, source.pixelHeight, request.videoWidth, request.videoHeight)
        val videoEffect: Effect = Presentation.createForWidthAndHeight(
            target.first,
            target.second,
            Presentation.LAYOUT_SCALE_TO_FIT,
        )
        val resampler = SonicAudioProcessor().apply {
            setOutputSampleRateHz(request.audioSampleRate)
        }
        val editedMediaItem = EditedMediaItem.Builder(MediaItem.fromUri(input.toURI().toString()))
            .setFrameRate(min(source.videoFrameRate.roundToInt().coerceAtLeast(1), request.videoFrameRate))
            .setEffects(Effects(listOf(resampler), listOf(videoEffect)))
            .build()

        val videoSettings = VideoEncoderSettings.Builder()
            .setBitrate(request.videoBitrate)
            .setBitrateMode(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
            .setiFrameIntervalSeconds(request.keyframeSecs.toFloat())
            .setMaxBFrames(0)
            .build()
        val audioSettings = AudioEncoderSettings.Builder()
            .setBitrate(request.audioBitrate)
            .setProfile(MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            .build()
        val encoderFactory = DefaultEncoderFactory.Builder(context)
            .setEnableFallback(false)
            .setVideoEncoderSelector(EncoderSelector.DEFAULT)
            .setRequestedVideoEncoderSettings(videoSettings)
            .setRequestedAudioEncoderSettings(audioSettings)
            .build()

        val completed = AtomicBoolean(false)
        val listener = object : Transformer.Listener {
            override fun onCompleted(composition: androidx.media3.transformer.Composition, exportResult: ExportResult) {
                if (!completed.compareAndSet(false, true)) return
                activeTransformer = null
                activeResult = null
                try {
                    SquareMp4FastStart.optimize(output)
                    createCover(output, cover, request)
                    val inspected = inspectOutput(output, cover, request)
                    result.success(inspected)
                } catch (error: Exception) {
                    output.delete()
                    cover.delete()
                    result.error("square_media_verify_failed", error.message, null)
                }
            }

            override fun onError(
                composition: androidx.media3.transformer.Composition,
                exportResult: ExportResult,
                exportException: ExportException,
            ) {
                if (!completed.compareAndSet(false, true)) return
                activeTransformer = null
                activeResult = null
                output.delete()
                cover.delete()
                result.error("square_media_transcode_failed", exportException.message, null)
            }
        }
        val transformer = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H265)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(encoderFactory)
            .setMuxerFactory(InAppMp4Muxer.Factory())
            .addListener(listener)
            .build()
        activeTransformer = transformer
        activeResult = result
        transformer.start(editedMediaItem, output.absolutePath)
        pollProgress(transformer, completed)
    }

    private fun pollProgress(transformer: Transformer, completed: AtomicBoolean) {
        if (completed.get() || activeTransformer !== transformer) return
        // 保持调用 Transformer#getProgress，确保长视频任务的内部状态持续可观测； / Keep calling Transformer#getProgress to ensure that the internal state of the long video task can be continuously observed;
        // Flutter 当前只展示“处理媒体”阶段，第三步上传协议不依赖该瞬时百分比。 / Flutter currently only shows the "processing media" stage, and the third upload protocol does not depend on the instantaneous percentage.
        transformer.getProgress(ProgressHolder())
        mainHandler.postDelayed({ pollProgress(transformer, completed) }, 500)
    }

    private fun hasHardwareCodec(encoder: Boolean): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        return if (encoder) {
            EncoderUtil.getSupportedEncoders(MimeTypes.VIDEO_H265)
                .any { EncoderUtil.isHardwareAccelerated(it, MimeTypes.VIDEO_H265) }
        } else {
            android.media.MediaCodecList(android.media.MediaCodecList.REGULAR_CODECS).codecInfos.any { info ->
                !info.isEncoder && info.isHardwareAccelerated &&
                    info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, ignoreCase = true) }
            }
        }
    }

    private data class SourceInfo(
        val videoSecs: Int,
        val pixelWidth: Int,
        val pixelHeight: Int,
        val videoFrameRate: Float,
        val isHdr: Boolean,
    )

    private fun inspectSource(file: File): SourceInfo {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            val video = (0 until extractor.trackCount)
                .map(extractor::getTrackFormat)
                .firstOrNull { it.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true }
                ?: throw IllegalArgumentException("文件不包含视频轨")
            val mime = video.getString(MediaFormat.KEY_MIME)
            require(mime != MediaFormat.MIMETYPE_VIDEO_DOLBY_VISION) { "禁止 Dolby Vision 视频" }
            val transfer = video.intOrNull(MediaFormat.KEY_COLOR_TRANSFER)
            val isHdr = transfer == MediaFormat.COLOR_TRANSFER_HLG ||
                transfer == MediaFormat.COLOR_TRANSFER_ST2084
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(file.absolutePath)
                val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                    ?.toLongOrNull() ?: 0L
                var width = video.getInteger(MediaFormat.KEY_WIDTH)
                var height = video.getInteger(MediaFormat.KEY_HEIGHT)
                val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                    ?.toIntOrNull() ?: 0
                if (rotation == 90 || rotation == 270) {
                    width = height.also { height = width }
                }
                val videoFrameRate = video.floatOrNull(MediaFormat.KEY_FRAME_RATE) ?: 30f
                return SourceInfo(ceil(durationMs / 1000.0).toInt(), width, height, videoFrameRate, isHdr)
            } finally {
                retriever.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun fitVideo(width: Int, height: Int, videoWidth: Int, videoHeight: Int): Pair<Int, Int> {
        val boundWidth = if (height > width) videoHeight else videoWidth
        val boundHeight = if (height > width) videoWidth else videoHeight
        val scale = min(1.0, min(boundWidth.toDouble() / width, boundHeight.toDouble() / height))
        val outputWidth = max(2, ((width * scale).roundToInt() / 2) * 2)
        val outputHeight = max(2, ((height * scale).roundToInt() / 2) * 2)
        return outputWidth to outputHeight
    }

    private fun createCover(video: File, cover: File, request: SquareVideoRequest) {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(video.absolutePath)
            val frame = retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: throw IllegalArgumentException("无法生成视频封面")
            val longest = max(frame.width, frame.height)
            val scale = min(1.0, request.coverDimension.toDouble() / longest)
            val scaled = if (scale < 1.0) {
                Bitmap.createScaledBitmap(
                    frame,
                    max(2, (frame.width * scale).roundToInt()),
                    max(2, (frame.height * scale).roundToInt()),
                    true,
                ).also { frame.recycle() }
            } else frame
            try {
                FileOutputStream(cover, false).use { output ->
                    require(scaled.compress(Bitmap.CompressFormat.PNG, 100, output)) {
                        "视频封面 PNG 编码失败"
                    }
                }
                require(cover.length() > 0) { "视频封面为空" }
            } finally {
                scaled.recycle()
            }
        } finally {
            retriever.release()
        }
    }

    private fun inspectOutput(video: File, cover: File, request: SquareVideoRequest): Map<String, Any> {
        require(video.length() in 1..request.videoMaxBytes) { "视频成品超过大小上限" }
        require(SquareMp4FastStart.isFastStart(video)) { "视频成品不是 faststart MP4" }
        require(SquareMp4FastStart.containsSampleEntry(video, "hvc1")) { "视频 sample entry 不是 hvc1" }
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(video.absolutePath)
            var videoFormat: MediaFormat? = null
            var durationUs = 0L
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mime = format.getString(MediaFormat.KEY_MIME).orEmpty()
                durationUs = max(durationUs, format.longOrNull(MediaFormat.KEY_DURATION) ?: 0L)
                if (mime.startsWith("video/")) {
                    require(mime == MediaFormat.MIMETYPE_VIDEO_HEVC) { "视频编码不是 HEVC" }
                    videoFormat = format
                } else if (mime.startsWith("audio/")) {
                    require(mime == MediaFormat.MIMETYPE_AUDIO_AAC) { "音频编码不是 AAC-LC" }
                    require(format.getInteger(MediaFormat.KEY_SAMPLE_RATE) == request.audioSampleRate) {
                        "音频采样率不是 48kHz"
                    }
                }
                extractor.selectTrack(index)
            }
            val format = videoFormat ?: throw IllegalArgumentException("成品缺少视频轨")
            require(durationUs > 0) { "视频成品时长不合法" }
            val peak = peakBitrate(extractor)
            val videoSecs = ceil(durationUs / 1_000_000.0).toInt()
            val average = (video.length() * 8_000_000L / durationUs).toInt()
            val transfer = format.intOrNull(MediaFormat.KEY_COLOR_TRANSFER)
            val isSdr = transfer == null || transfer == MediaFormat.COLOR_TRANSFER_SDR_VIDEO
            return mapOf(
                "video_secs" to videoSecs,
                "pixel_width" to format.getInteger(MediaFormat.KEY_WIDTH),
                "pixel_height" to format.getInteger(MediaFormat.KEY_HEIGHT),
                "video_frame_rate" to (format.floatOrNull(MediaFormat.KEY_FRAME_RATE) ?: request.videoFrameRate.toFloat()),
                "video_average_bitrate" to average,
                "video_peak_bitrate" to peak,
                "byte_size" to video.length(),
                "cover_byte_size" to cover.length(),
                "video_codec" to "hevc",
                "sample_entry" to "hvc1",
                "fast_start" to true,
                "is_sdr" to isSdr,
            )
        } finally {
            extractor.release()
        }
    }

    private fun peakBitrate(extractor: MediaExtractor): Int {
        val buckets = mutableMapOf<Long, Long>()
        while (true) {
            val sampleSize = extractor.sampleSize
            val sampleTime = extractor.sampleTime
            if (sampleSize < 0 || sampleTime < 0) break
            val second = sampleTime / 1_000_000L
            buckets[second] = (buckets[second] ?: 0L) + sampleSize * 8L
            if (!extractor.advance()) break
        }
        return (buckets.values.maxOrNull() ?: 0L).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
    }
}

private fun MediaFormat.intOrNull(key: String): Int? =
    if (containsKey(key)) getInteger(key) else null

private fun MediaFormat.longOrNull(key: String): Long? =
    if (containsKey(key)) getLong(key) else null

private fun MediaFormat.floatOrNull(key: String): Float? =
    if (containsKey(key)) getNumber(key)?.toFloat() else null

// 将单mdat MP4的moov前置并严格修正样本偏移。 / Put the moov of single mdat MP4 in front and strictly correct the sample offset.



/**
 * 把普通 MP4 的 moov 移到首个 mdat 前，并同步修正 stco/co64 数据偏移。 / Move the moov of ordinary MP4 to the first mdat, and synchronously correct the stco/co64 data offset.
 *
 * 只接受 Media3 生成的单 mdat 非分片 MP4；遇到未知或越界结构立即失败，不猜测修复。 / Only single mdat non-schimmed MP4 generated by Media3 is accepted; if it encounters an unknown or cross-border structure, it will fail immediately and will not be repaired.
 */
object SquareMp4FastStart {
    private const val MAX_MOOV_BYTES = 64L * 1024 * 1024

    data class Atom(val offset: Long, val size: Long, val headerSize: Int, val type: String)

    fun optimize(file: File) {
        val atoms = topLevelAtoms(file)
        val moov = atoms.singleOrNull { it.type == "moov" }
            ?: throw IllegalArgumentException("MP4 缺少唯一 moov")
        val mdat = atoms.singleOrNull { it.type == "mdat" }
            ?: throw IllegalArgumentException("MP4 缺少唯一 mdat")
        if (moov.offset < mdat.offset) return
        require(moov.size <= MAX_MOOV_BYTES) { "MP4 moov 过大" }

        val prefix = atoms.filter { it.offset < mdat.offset && it.type != "moov" }
        val newMdatOffset = prefix.sumOf { it.size } + moov.size
        val delta = (newMdatOffset + mdat.headerSize) - (mdat.offset + mdat.headerSize)
        val moovBytes = RandomAccessFile(file, "r").use { input ->
            input.seek(moov.offset)
            ByteArray(moov.size.toInt()).also(input::readFully)
        }
        patchChunkOffsets(moovBytes, delta)

        val temporary = File(file.parentFile, "${file.name}.faststart")
        RandomAccessFile(file, "r").use { input ->
            RandomAccessFile(temporary, "rw").use { output ->
                output.setLength(0)
                for (atom in atoms) {
                    if (atom.offset >= mdat.offset || atom.type == "moov") continue
                    copyAtom(input, output, atom)
                }
                output.write(moovBytes)
                for (atom in atoms) {
                    if (atom.offset < mdat.offset || atom.type == "moov") continue
                    copyAtom(input, output, atom)
                }
            }
        }
        require(temporary.length() == file.length()) { "MP4 faststart 重写长度不一致" }
        if (!file.delete() || !temporary.renameTo(file)) {
            temporary.delete()
            throw IllegalStateException("MP4 faststart 原子替换失败")
        }
        require(isFastStart(file)) { "MP4 faststart 校验失败" }
    }

    fun isFastStart(file: File): Boolean {
        val atoms = topLevelAtoms(file)
        val moov = atoms.indexOfFirst { it.type == "moov" }
        val mdat = atoms.indexOfFirst { it.type == "mdat" }
        return moov >= 0 && mdat >= 0 && moov < mdat
    }

    fun containsSampleEntry(file: File, entry: String): Boolean {
        require(entry.length == 4)
        val atom = topLevelAtoms(file).singleOrNull { it.type == "moov" } ?: return false
        if (atom.size > MAX_MOOV_BYTES) return false
        val needle = entry.toByteArray(Charsets.US_ASCII)
        val bytes = RandomAccessFile(file, "r").use { input ->
            input.seek(atom.offset)
            ByteArray(atom.size.toInt()).also(input::readFully)
        }
        return bytes.indices.any { index ->
            index + needle.size <= bytes.size &&
                needle.indices.all { bytes[index + it] == needle[it] }
        }
    }

    fun topLevelAtoms(file: File): List<Atom> = RandomAccessFile(file, "r").use { input ->
        val atoms = mutableListOf<Atom>()
        var offset = 0L
        while (offset < input.length()) {
            input.seek(offset)
            val size32 = input.readInt().toLong() and 0xffff_ffffL
            val typeBytes = ByteArray(4).also(input::readFully)
            val type = typeBytes.toString(Charsets.US_ASCII)
            val headerSize = if (size32 == 1L) 16 else 8
            val size = when (size32) {
                0L -> input.length() - offset
                1L -> input.readLong()
                else -> size32
            }
            require(size >= headerSize && offset + size <= input.length()) { "MP4 atom 越界" }
            atoms += Atom(offset, size, headerSize, type)
            offset += size
        }
        require(offset == input.length()) { "MP4 atom 未覆盖完整文件" }
        atoms
    }

    private fun patchChunkOffsets(moov: ByteArray, delta: Long) {
        patchBoxes(moov, 8, moov.size, delta)
    }

    private fun patchBoxes(bytes: ByteArray, start: Int, end: Int, delta: Long) {
        var offset = start
        while (offset + 8 <= end) {
            val size32 = uint32(bytes, offset)
            val header = if (size32 == 1L) 16 else 8
            val size = if (size32 == 1L) int64(bytes, offset + 8) else size32
            if (size < header || offset + size > end) return
            val type = String(bytes, offset + 4, 4, Charsets.US_ASCII)
            when (type) {
                "stco" -> patchStco(bytes, offset + header, (offset + size).toInt(), delta)
                "co64" -> patchCo64(bytes, offset + header, (offset + size).toInt(), delta)
                "moov", "trak", "mdia", "minf", "stbl", "edts", "dinf", "udta", "meta" -> {
                    val childStart = offset + header + if (type == "meta") 4 else 0
                    patchBoxes(bytes, childStart, (offset + size).toInt(), delta)
                }
            }
            offset += size.toInt()
        }
    }

    private fun patchStco(bytes: ByteArray, start: Int, end: Int, delta: Long) {
        require(start + 8 <= end) { "stco 头越界" }
        val count = uint32(bytes, start + 4).toInt()
        require(start + 8L + count * 4L <= end) { "stco 条目越界" }
        for (index in 0 until count) {
            val position = start + 8 + index * 4
            val value = uint32(bytes, position) + delta
            require(value in 0..0xffff_ffffL) { "stco 偏移溢出" }
            ByteBuffer.wrap(bytes, position, 4).order(ByteOrder.BIG_ENDIAN).putInt(value.toInt())
        }
    }

    private fun patchCo64(bytes: ByteArray, start: Int, end: Int, delta: Long) {
        require(start + 8 <= end) { "co64 头越界" }
        val count = uint32(bytes, start + 4).toInt()
        require(start + 8L + count * 8L <= end) { "co64 条目越界" }
        for (index in 0 until count) {
            val position = start + 8 + index * 8
            val value = int64(bytes, position) + delta
            require(value >= 0) { "co64 偏移溢出" }
            ByteBuffer.wrap(bytes, position, 8).order(ByteOrder.BIG_ENDIAN).putLong(value)
        }
    }

    private fun copyAtom(input: RandomAccessFile, output: RandomAccessFile, atom: Atom) {
        input.seek(atom.offset)
        var remaining = atom.size
        val buffer = ByteArray(1024 * 1024)
        while (remaining > 0) {
            val count = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
            require(count > 0) { "MP4 atom 复制提前结束" }
            output.write(buffer, 0, count)
            remaining -= count
        }
    }

    private fun uint32(bytes: ByteArray, offset: Int): Long =
        ByteBuffer.wrap(bytes, offset, 4).order(ByteOrder.BIG_ENDIAN).int.toLong() and 0xffff_ffffL

    private fun int64(bytes: ByteArray, offset: Int): Long =
        ByteBuffer.wrap(bytes, offset, 8).order(ByteOrder.BIG_ENDIAN).long
}
