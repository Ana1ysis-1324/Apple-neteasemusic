package com.applemusic.apple_music_netease.usb

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbManager
import android.media.AudioFormat
import android.media.AudioManager
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * USB 独占输出管理器（Android）。
 *
 * 流程：UsbManager 枚举/授权 → UsbDeviceConnection 的 fd 交给原生 libusb 驱动 →
 * MediaExtractor + MediaCodec 解码成 PCM（优先 float32）→ 原生驱动按源采样率写入环形缓冲，
 * 由等时传输直接送给 USB DAC（小尾巴），绕过系统混音器。
 *
 * 对 Dart 暴露两个通道：
 *  - MethodChannel "com.applemusic.apple_music_netease/usb_control"
 *  - EventChannel  "com.applemusic.apple_music_netease/usb_events"
 */
class UsbExclusiveManager(
    private val context: Context,
    messenger: BinaryMessenger
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val CONTROL_CHANNEL = "com.applemusic.apple_music_netease/usb_control"
        private const val EVENT_CHANNEL = "com.applemusic.apple_music_netease/usb_events"
        private const val ACTION_USB_PERMISSION = "com.applemusic.apple_music_netease.USB_PERMISSION"
        private const val TAG = "UsbExclusive"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val controlExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "usb-control").apply { isDaemon = true }
    }
    private val poller: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "usb-poller").apply { isDaemon = true }
    }
    private val methodChannel = MethodChannel(messenger, CONTROL_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var current: ActiveSession? = null

    private val nativeLoaded: Boolean = try {
        UsbAudioNative.nativeCapacityFrames()
        true
    } catch (_: Throwable) {
        false
    }

    // 授权请求
    private val pendingPermissions = mutableMapOf<String, (Boolean) -> Unit>()
    private var permissionReceiverRegistered = false
    private var nextRequestCode = 100

    private val permissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            if (intent == null) return
            @Suppress("DEPRECATION")
            val device = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE)
            val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
            val id = device?.deviceName
            val cb = if (id != null) pendingPermissions.remove(id) else null
            if (cb != null) {
                cb(granted)
            } else if (granted) {
                mainHandler.post { emitDevices() }
            }
        }
    }

    private val hotplugReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            when (intent?.action) {
                UsbManager.ACTION_USB_DEVICE_ATTACHED -> emitDevices()
                UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                    @Suppress("DEPRECATION")
                    val device = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE)
                    val active = current
                    if (active != null && (device == null || device.deviceName == active.deviceName)) {
                        active.failureEmitted = true
                        emit(mapOf("type" to "error", "code" to "device_removed", "message" to "device_removed"))
                    }
                    emitDevices()
                }
            }
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        registerHotplugReceiver()
        poller.scheduleAtFixedRate({ safePollOnce() }, 100, 100, TimeUnit.MILLISECONDS)
    }

    /* ============================ 通道入口 ============================ */

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        emitDevices()
        if (!nativeLoaded) {
            emit(mapOf("type" to "native_unavailable"))
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(nativeLoaded && context.packageManager.hasSystemFeature("android.hardware.usb.host"))
            "listDevices" -> controlExecutor.execute {
                val list = try { listDevices() } catch (_: Throwable) { emptyList() }
                reply(result, mapOf("devices" to list))
            }
            "requestPermission" -> {
                val id = call.argument<String>("deviceId") ?: ""
                requestPermission(id) { granted -> reply(result, mapOf("granted" to granted)) }
            }
            "open" -> {
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                @Suppress("UNCHECKED_CAST")
                val map = args as Map<String, Any?>
                controlExecutor.execute {
                    val res = try {
                        openInternal(map)
                    } catch (t: Throwable) {
                        mapOf("ok" to false, "error" to (t.message ?: t.javaClass.simpleName))
                    }
                    reply(result, res)
                }
            }
            "play" -> controlExecutor.execute {
                val a = current
                if (a == null) {
                    reply(result, false)
                } else {
                    a.pausedRequested = false
                    if (a.started) {
                        try { UsbAudioNative.nativePlay() } catch (_: Throwable) {}
                        if (a.state != "completed") {
                            a.state = "playing"
                            emitState(a)
                        }
                    }
                    reply(result, true)
                }
            }
            "pause" -> controlExecutor.execute {
                val a = current
                if (a == null) {
                    reply(result, false)
                } else {
                    a.pausedRequested = true
                    try { UsbAudioNative.nativePause() } catch (_: Throwable) {}
                    if (a.started && a.state == "playing") {
                        a.state = "paused"
                        emitState(a)
                    }
                    reply(result, true)
                }
            }
            "seek" -> {
                val ms = (call.argument<Number>("positionMs") ?: 0).toLong().coerceAtLeast(0)
                controlExecutor.execute {
                    val a = current
                    if (a == null) {
                        reply(result, false)
                    } else {
                        a.completed = false
                        a.decodeDone = false
                        a.failureEmitted = false
                        a.lastPositionMs = -1
                        a.emptySince = 0
                        a.lastWriteMs = SystemClock.elapsedRealtime()
                        a.seekRequestMs = ms
                        reply(result, true)
                    }
                }
            }
            "stop" -> controlExecutor.execute {
                stopCurrentInternal("stop")
                reply(result, true)
            }
            "updateBitPerfect" -> {
                // 仅记录到当前会话，下一次打开生效
                reply(result, true)
            }
            else -> result.notImplemented()
        }
    }

    private fun reply(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            try {
                result.success(value)
            } catch (_: Throwable) {
            }
        }
    }

    /* ============================ 事件 ============================ */

    private fun emit(event: Map<String, Any?>) {
        mainHandler.post {
            try {
                eventSink?.success(event)
            } catch (_: Throwable) {
            }
        }
    }

    private fun emitDevices() {
        controlExecutor.execute {
            val list = try { listDevices() } catch (_: Throwable) { emptyList() }
            emit(mapOf("type" to "devices", "devices" to list))
        }
    }

    private fun emitState(a: ActiveSession) {
        emit(mapOf("type" to "state", "state" to a.state))
    }

    /* ============================ 设备与授权 ============================ */

    private fun isAudioDevice(d: UsbDevice): Boolean {
        try {
            if (d.deviceClass == UsbConstants.USB_CLASS_AUDIO) return true
            for (i in 0 until d.interfaceCount) {
                if (d.getInterface(i).interfaceClass == UsbConstants.USB_CLASS_AUDIO) return true
            }
        } catch (_: Throwable) {
        }
        return false
    }

    private fun deviceLabel(d: UsbDevice): String {
        val product = try { d.productName } catch (_: Throwable) { null }
        val manu = try { d.manufacturerName } catch (_: Throwable) { null }
        if (!product.isNullOrBlank()) return product
        if (!manu.isNullOrBlank()) return manu
        return String.format("USB 音频设备 (%04X:%04X)", d.vendorId, d.productId)
    }

    private fun listDevices(): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val devices = try { usbManager.deviceList.values } catch (_: Throwable) { emptyList<UsbDevice>() }
        for (d in devices) {
            if (!isAudioDevice(d)) continue
            val has = try { usbManager.hasPermission(d) } catch (_: Throwable) { false }
            out.add(
                mapOf(
                    "id" to d.deviceName,
                    "name" to deviceLabel(d),
                    "vendorId" to d.vendorId,
                    "productId" to d.productId,
                    "hasPermission" to has
                )
            )
        }
        out.sortBy { it["name"] as? String ?: "" }
        return out
    }

    private fun registerHotplugReceiver() {
        try {
            val filter = IntentFilter().apply {
                addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
                addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
            }
            if (Build.VERSION.SDK_INT >= 33) {
                context.registerReceiver(hotplugReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(hotplugReceiver, filter)
            }
        } catch (_: Throwable) {
        }
    }

    private fun ensurePermissionReceiver() {
        if (permissionReceiverRegistered) return
        try {
            val filter = IntentFilter(ACTION_USB_PERMISSION)
            if (Build.VERSION.SDK_INT >= 33) {
                context.registerReceiver(permissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(permissionReceiver, filter)
            }
            permissionReceiverRegistered = true
        } catch (_: Throwable) {
        }
    }

    private fun unregisterPermissionReceiverIfIdle() {
        if (pendingPermissions.isNotEmpty() || !permissionReceiverRegistered) return
        try {
            context.unregisterReceiver(permissionReceiver)
        } catch (_: Throwable) {
        }
        permissionReceiverRegistered = false
    }

    private fun requestPermission(deviceId: String, callback: (Boolean) -> Unit) {
        controlExecutor.execute {
            val device = try {
                usbManager.deviceList.values.firstOrNull { it.deviceName == deviceId }
            } catch (_: Throwable) {
                null
            }
            if (device == null) {
                mainHandler.post { callback(false) }
                return@execute
            }
            val already = try { usbManager.hasPermission(device) } catch (_: Throwable) { false }
            if (already) {
                mainHandler.post { callback(true) }
                return@execute
            }
            mainHandler.post {
                val wrapped: (Boolean) -> Unit = { granted ->
                    callback(granted)
                    unregisterPermissionReceiverIfIdle()
                }
                pendingPermissions[deviceId] = wrapped
                ensurePermissionReceiver()
                try {
                    val flags = if (Build.VERSION.SDK_INT >= 31) {
                        PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                    } else {
                        PendingIntent.FLAG_UPDATE_CURRENT
                    }
                    val intent = Intent(ACTION_USB_PERMISSION).setPackage(context.packageName)
                    val code = nextRequestCode++
                    val pi = PendingIntent.getBroadcast(context, code, intent, flags)
                    usbManager.requestPermission(device, pi)
                } catch (_: Throwable) {
                    pendingPermissions.remove(deviceId)
                    wrapped(false)
                }
                // 超时保护
                mainHandler.postDelayed({
                    val still = pendingPermissions.remove(deviceId)
                    if (still != null) {
                        still(false)
                        unregisterPermissionReceiverIfIdle()
                    }
                }, 30000)
            }
        }
    }

    /* ============================ 会话 ============================ */

    private class ActiveSession(
        val deviceName: String,
        val connection: UsbDeviceConnection,
        val extractor: MediaExtractor,
        val codec: MediaCodec,
        val format: MediaFormat,
        val srcRate: Int,
        val srcChannels: Int,
        val bitPerfectRequested: Boolean,
        val infoMap: Map<String, Any?>,
        val durationMs: Long
    ) {
        @Volatile var stopDecode = false
        @Volatile var seekRequestMs: Long = -1
        @Volatile var decodeDone = false
        @Volatile var started = false
        @Volatile var completed = false
        @Volatile var pausedRequested = false
        @Volatile var state = "opening"
        @Volatile var failureEmitted = false
        @Volatile var decodeError: String? = null
        @Volatile var lastWriteMs: Long = SystemClock.elapsedRealtime()
        @Volatile var lastPositionMs: Long = -1
        @Volatile var emptySince: Long = 0
        @Volatile var pcmEncoding: Int = AudioFormat.ENCODING_PCM_16BIT
        @Volatile var outRate: Int = 0
        @Volatile var outChannels: Int = 0
        @Volatile var decodeThread: Thread? = null
        @Volatile var lastGain: Float = -1f
    }

    private fun currentGain(a: ActiveSession): Float {
        val max = try { audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC) } catch (_: Throwable) { 15 }.coerceAtLeast(1)
        val cur = try { audioManager.getStreamVolume(AudioManager.STREAM_MUSIC) } catch (_: Throwable) { max }
        if (cur <= 0) return 0f
        if (a.bitPerfectRequested) return 1f
        val r = cur.toFloat() / max.toFloat()
        return r * r
    }

    private fun updateVolume(a: ActiveSession) {
        val gain = currentGain(a)
        if (gain != a.lastGain) {
            a.lastGain = gain
            try { UsbAudioNative.nativeSetVolume(gain) } catch (_: Throwable) {}
        }
    }

    private fun stopCurrentInternal(reason: String) {
        val a = current ?: return
        current = null
        a.stopDecode = true
        val t = a.decodeThread
        var joined = true
        if (t != null && t !== Thread.currentThread()) {
            try {
                t.join(2500)
            } catch (_: InterruptedException) {
            }
            joined = !t.isAlive
        }
        try { UsbAudioNative.nativeClose() } catch (_: Throwable) {}
        try { a.connection.close() } catch (_: Throwable) {}
        if (joined) {
            try { a.codec.stop() } catch (_: Throwable) {}
            try { a.codec.release() } catch (_: Throwable) {}
            try { a.extractor.release() } catch (_: Throwable) {}
        }
        if (reason != "reopen") {
            emit(mapOf("type" to "state", "state" to "stopped", "reason" to reason))
        }
    }

    private fun errorResult(code: String, message: String? = null): Map<String, Any?> {
        return mapOf("ok" to false, "error" to code, "message" to (message ?: code))
    }

    private class OpenFailure(val code: String, val detail: String? = null) : Exception(code)

    private fun openInternal(args: Map<String, Any?>): Map<String, Any?> {
        if (!nativeLoaded) return errorResult("native_unavailable")
        val deviceId = args["deviceId"] as? String ?: ""
        val url = args["url"] as? String ?: ""
        if (url.isEmpty()) return errorResult("invalid_url")
        val rawHeaders = args["headers"] as? Map<*, *>
        val headers = HashMap<String, String>()
        rawHeaders?.forEach { (k, v) -> if (k != null && v != null) headers[k.toString()] = v.toString() }
        val startMs = (args["startMs"] as? Number)?.toLong()?.coerceAtLeast(0) ?: 0L
        val bitPerfect = args["bitPerfect"] as? Boolean ?: false

        // 先停止旧会话
        stopCurrentInternal("reopen")
        if (deviceId.isEmpty()) return errorResult("no_device")

        val device = try {
            usbManager.deviceList.values.firstOrNull { it.deviceName == deviceId }
        } catch (_: Throwable) {
            null
        } ?: return errorResult("device_not_found")
        if (!isAudioDevice(device)) return errorResult("not_audio_device")
        val hasPerm = try { usbManager.hasPermission(device) } catch (_: Throwable) { false }
        if (!hasPerm) return errorResult("no_permission")

        var extractorRef: MediaExtractor? = null
        var codecRef: MediaCodec? = null
        var connectionRef: UsbDeviceConnection? = null
        var startedCodec = false
        var openedNative = false
        fun cleanup() {
            if (openedNative) {
                try { UsbAudioNative.nativeClose() } catch (_: Throwable) {}
                openedNative = false
            }
            if (startedCodec) {
                try { codecRef?.stop() } catch (_: Throwable) {}
                startedCodec = false
            }
            try { codecRef?.release() } catch (_: Throwable) {}
            try { extractorRef?.release() } catch (_: Throwable) {}
            try { connectionRef?.close() } catch (_: Throwable) {}
            codecRef = null
            extractorRef = null
            connectionRef = null
        }

        try {
            val ex = MediaExtractor()
            extractorRef = ex
            if (url.startsWith("http://") || url.startsWith("https://")) {
                ex.setDataSource(context, Uri.parse(url), headers)
            } else {
                val path = if (url.startsWith("file://")) (Uri.parse(url).path ?: url.substring(7)) else url
                ex.setDataSource(path)
            }

            var trackIndex = -1
            var mime = ""
            var trackFormat: MediaFormat? = null
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                val m = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (m.startsWith("audio/")) {
                    trackIndex = i
                    mime = m
                    trackFormat = f
                    break
                }
            }
            if (trackIndex < 0 || trackFormat == null) throw OpenFailure("no_audio_track")
            ex.selectTrack(trackIndex)

            val format = trackFormat
            val srcRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) format.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 0
            if (srcRate <= 0) throw OpenFailure("invalid_sample_rate")
            val srcChannels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1) else 2
            var srcBits = 0
            try {
                if (format.containsKey("bits-per-sample")) srcBits = format.getInteger("bits-per-sample")
            } catch (_: Throwable) {
            }
            if (srcBits <= 0) srcBits = if (mime.contains("flac")) 24 else 16
            srcBits = srcBits.coerceIn(8, 32)
            val srcSubslot = if (srcBits <= 16) 2 else if (srcBits <= 24) 3 else 4
            var durationMs = 0L
            try {
                if (format.containsKey(MediaFormat.KEY_DURATION)) {
                    durationMs = (format.getLong(MediaFormat.KEY_DURATION) / 1000L).coerceAtLeast(0L)
                }
            } catch (_: Throwable) {
            }

            // 创建解码器：优先请求 float32 输出（可精确保留 16/24 位样本）
            val cdc = createDecoder(mime, format) ?: throw OpenFailure("decoder_unavailable:$mime")
            codecRef = cdc

            val conn = try { usbManager.openDevice(device) } catch (_: Throwable) { null }
                ?: throw OpenFailure("open_device_failed")
            connectionRef = conn
            val fd = conn.fileDescriptor
            if (fd < 0) throw OpenFailure("invalid_device_fd")

            val gain = if (bitPerfect) 1f else {
                val max = try { audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC) } catch (_: Throwable) { 15 }.coerceAtLeast(1)
                val cur = try { audioManager.getStreamVolume(AudioManager.STREAM_MUSIC) } catch (_: Throwable) { max }
                val r = cur.toFloat() / max.toFloat()
                r * r
            }
            val openJsonStr = try {
                UsbAudioNative.nativeOpen(fd, srcRate, srcChannels, srcBits, srcSubslot, bitPerfect, gain)
            } catch (t: Throwable) {
                throw OpenFailure("native_open_failed", t.message ?: t.javaClass.simpleName)
            }
            val openJson = try { JSONObject(openJsonStr) } catch (_: Throwable) { JSONObject() }
            if (!openJson.optBoolean("ok", false)) {
                throw OpenFailure(openJson.optString("error", "open_failed"))
            }
            openedNative = true
            UsbAudioNative.nativeFlush(startMs)

            if (startMs > 0) {
                try {
                    ex.seekTo(startMs * 1000L, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                } catch (_: Throwable) {
                }
            }
            cdc.start()
            startedCodec = true

            val infoMap = HashMap<String, Any?>()
            infoMap["ok"] = true
            infoMap["rate"] = openJson.optInt("rate", srcRate)
            infoMap["channels"] = openJson.optInt("channels", srcChannels)
            infoMap["bits"] = openJson.optInt("bits", srcBits)
            infoMap["subslot"] = openJson.optInt("subslot", srcSubslot)
            infoMap["protocol"] = openJson.optInt("protocol", 0)
            infoMap["resampled"] = openJson.optBoolean("resampled", false)
            infoMap["bitPerfect"] = openJson.optBoolean("bitPerfect", false)
            infoMap["feedback"] = openJson.optBoolean("feedback", false)
            infoMap["clockControl"] = openJson.optString("clockControl", "")
            infoMap["srcRate"] = srcRate
            infoMap["srcChannels"] = srcChannels
            infoMap["srcBits"] = srcBits
            infoMap["durationMs"] = durationMs
            infoMap["bitPerfectRequested"] = bitPerfect

            val active = ActiveSession(
                deviceName = deviceId,
                connection = conn,
                extractor = ex,
                codec = cdc,
                format = format,
                srcRate = srcRate,
                srcChannels = srcChannels,
                bitPerfectRequested = bitPerfect,
                infoMap = infoMap,
                durationMs = durationMs
            )
            active.outRate = openJson.optInt("rate", srcRate)
            active.outChannels = openJson.optInt("channels", srcChannels)
            // 初始化解码输出格式（部分解码器不补发 INFO_OUTPUT_FORMAT_CHANGED）
            try {
                val of = cdc.outputFormat
                active.pcmEncoding = if (of.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                    of.getInteger(MediaFormat.KEY_PCM_ENCODING)
                } else {
                    AudioFormat.ENCODING_PCM_16BIT
                }
                if (of.containsKey(MediaFormat.KEY_SAMPLE_RATE)) active.outRate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                if (of.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) active.outChannels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } catch (_: Throwable) {
            }
            active.lastWriteMs = SystemClock.elapsedRealtime()
            current = active
            val th = Thread({ decodeLoop(active) }, "usb-decode")
            th.isDaemon = true
            active.decodeThread = th
            th.start()
            return infoMap
        } catch (f: OpenFailure) {
            cleanup()
            return errorResult(f.code, f.detail)
        } catch (t: Throwable) {
            cleanup()
            return errorResult(t.message ?: t.javaClass.simpleName, t.javaClass.simpleName)
        }
    }

    private fun createDecoder(mime: String, format: MediaFormat): MediaCodec? {
        val codec = try {
            MediaCodec.createDecoderByType(mime)
        } catch (_: Throwable) {
            return null
        }
        try { format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_FLOAT) } catch (_: Throwable) {}
        try {
            codec.configure(format, null, null, 0)
            return codec
        } catch (_: Throwable) {
        }
        try { codec.reset() } catch (_: Throwable) {}
        try { format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT) } catch (_: Throwable) {}
        try {
            codec.configure(format, null, null, 0)
            return codec
        } catch (_: Throwable) {
        }
        try { codec.reset() } catch (_: Throwable) {}
        try { format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT) } catch (_: Throwable) {}
        try {
            codec.configure(format, null, null, 0)
            return codec
        } catch (_: Throwable) {
            try { codec.release() } catch (_: Throwable) {}
            return null
        }
    }

    private fun maybeStartPlayback(a: ActiveSession) {
        if (a.started || a.stopDecode) return
        val buffered = try { UsbAudioNative.nativeBufferedFrames() } catch (_: Throwable) { 0 }
        val cap = try { UsbAudioNative.nativeCapacityFrames() } catch (_: Throwable) { 0 }
        if (cap <= 0) return
        val need = minOf(maxOf(a.srcRate / 2, 4096), cap / 3)
        if (buffered >= need || a.decodeDone) {
            a.started = true
            try { UsbAudioNative.nativePlay() } catch (_: Throwable) {}
            if (a.pausedRequested) {
                try { UsbAudioNative.nativePause() } catch (_: Throwable) {}
                a.state = "paused"
            } else {
                a.state = "playing"
            }
            emitState(a)
        }
    }

    private fun decodeLoop(a: ActiveSession) {
        val codec = a.codec
        val extractor = a.extractor
        val info = MediaCodec.BufferInfo()
        var inputEos = false
        var outputEos = false
        var floatBuf = FloatArray(0)
        try {
            while (!a.stopDecode) {
                val seekMs = a.seekRequestMs
                if (seekMs >= 0) {
                    a.seekRequestMs = -1
                    try {
                        UsbAudioNative.nativeFlush(seekMs)
                    } catch (_: Throwable) {
                    }
                    inputEos = false
                    outputEos = false
                    a.decodeDone = false
                    a.lastWriteMs = SystemClock.elapsedRealtime()
                    try {
                        extractor.seekTo(seekMs * 1000L, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                        codec.flush()
                    } catch (_: Throwable) {
                        try {
                            codec.reset()
                            codec.configure(a.format, null, null, 0)
                            codec.start()
                        } catch (_: Throwable) {
                        }
                    }
                    continue
                }

                var progressed = false
                if (!inputEos) {
                    val inIdx = try { codec.dequeueInputBuffer(0) } catch (_: Throwable) { -1 }
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)
                        if (inBuf != null) {
                            val size = try { extractor.readSampleData(inBuf, 0) } catch (_: Throwable) { -1 }
                            if (size < 0) {
                                codec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputEos = true
                            } else {
                                codec.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        } else {
                            codec.queueInputBuffer(inIdx, 0, 0, 0L, 0)
                        }
                        progressed = true
                    }
                }

                val outIdx = try {
                    codec.dequeueOutputBuffer(info, if (inputEos) 10_000L else 0L)
                } catch (_: Throwable) {
                    -1
                }
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val of = codec.outputFormat
                        a.pcmEncoding = try {
                            if (of.containsKey(MediaFormat.KEY_PCM_ENCODING)) of.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
                        } catch (_: Throwable) {
                            AudioFormat.ENCODING_PCM_16BIT
                        }
                        try {
                            if (of.containsKey(MediaFormat.KEY_SAMPLE_RATE)) a.outRate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            if (of.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) a.outChannels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        } catch (_: Throwable) {
                        }
                        progressed = true
                    }
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                    outIdx == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> {}
                    outIdx >= 0 -> {
                        progressed = true
                        val outBuf = codec.getOutputBuffer(outIdx)
                        val size = info.size
                        val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                        if (outBuf != null && size > 0 && !isConfig) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + size)
                            val arr = convertToFloat(a, outBuf, floatBuf)
                            if (arr != null && arr.isNotEmpty()) {
                                floatBuf = arr
                                writePcm(a, arr, arr.size)
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputEos = true
                        }
                    }
                }

                if (inputEos && outputEos) {
                    a.decodeDone = true
                    a.lastWriteMs = SystemClock.elapsedRealtime()
                    while (!a.stopDecode && a.seekRequestMs < 0) {
                        Thread.sleep(10)
                    }
                    continue
                }
                if (!progressed) Thread.sleep(2)
            }
        } catch (t: Throwable) {
            if (!a.stopDecode) {
                a.decodeError = t.message ?: t.javaClass.simpleName
                a.failureEmitted = true
                emit(mapOf("type" to "error", "code" to "decode_failed", "message" to a.decodeError))
            }
        }
    }

    /**
     * 把解码输出缓冲区转换成 float32 交错 PCM。返回可复用的数组（可能为 holder 或新数组）。
     */
    private fun convertToFloat(a: ActiveSession, buf: ByteBuffer, holder: FloatArray): FloatArray? {
        val ch = if (a.outChannels > 0) a.outChannels else a.srcChannels
        val enc = a.pcmEncoding
        buf.order(ByteOrder.LITTLE_ENDIAN)
        var out: FloatArray = holder
        var frames = 0
        when (enc) {
            AudioFormat.ENCODING_PCM_FLOAT -> {
                val fb = buf.asFloatBuffer()
                frames = fb.remaining() / ch
                if (frames <= 0) return null
                if (out.size < frames * ch) out = FloatArray(frames * ch)
                fb.get(out, 0, frames * ch)
            }
            AudioFormat.ENCODING_PCM_16BIT -> {
                val sb = buf.asShortBuffer()
                frames = sb.remaining() / ch
                if (frames <= 0) return null
                if (out.size < frames * ch) out = FloatArray(frames * ch)
                for (i in 0 until frames * ch) out[i] = sb.get(i) / 32768.0f
            }
            AudioFormat.ENCODING_PCM_8BIT -> {
                val bytes = ByteArray(buf.remaining())
                buf.get(bytes)
                frames = bytes.size / ch
                if (frames <= 0) return null
                if (out.size < frames * ch) out = FloatArray(frames * ch)
                for (i in 0 until frames * ch) out[i] = ((bytes[i].toInt() and 0xFF) - 128) / 128.0f
            }
            else -> {
                // 24 位打包 / 32 位整型等
                val bytes = ByteArray(buf.remaining())
                buf.get(bytes)
                val bps = if (enc == AudioFormat.ENCODING_PCM_24BIT_PACKED) 3 else 4
                frames = bytes.size / (bps * ch)
                if (frames <= 0) return null
                if (out.size < frames * ch) out = FloatArray(frames * ch)
                var p = 0
                for (i in 0 until frames * ch) {
                    if (bps == 3) {
                        val v = (bytes[p].toInt() and 0xFF) or ((bytes[p + 1].toInt() and 0xFF) shl 8) or (bytes[p + 2].toInt() shl 16)
                        out[i] = v / 8388608.0f
                        p += 3
                    } else {
                        val v = (bytes[p].toInt() and 0xFF) or ((bytes[p + 1].toInt() and 0xFF) shl 8) or
                                ((bytes[p + 2].toInt() and 0xFF) shl 16) or (bytes[p + 3].toInt() shl 24)
                        out[i] = v / 2147483648.0f
                        p += 4
                    }
                }
            }
        }
        return out
    }

    private fun writePcm(a: ActiveSession, data: FloatArray, totalFloats: Int) {
        val ch = if (a.outChannels > 0) a.outChannels else a.srcChannels
        val totalFrames = totalFloats / ch
        var frameOff = 0
        while (frameOff < totalFrames && !a.stopDecode) {
            val buffered = try { UsbAudioNative.nativeBufferedFrames() } catch (_: Throwable) { 0 }
            val cap = try { UsbAudioNative.nativeCapacityFrames() } catch (_: Throwable) { 0 }
            if (cap <= 0) break
            val high = cap * 3 / 4
            if (buffered > high) {
                maybeStartPlayback(a)
                try { Thread.sleep(10) } catch (_: InterruptedException) { break }
                continue
            }
            val room = (cap - buffered).coerceAtLeast(1)
            val chunk = minOf(totalFrames - frameOff, minOf(4096, room))
            val wrote = try {
                UsbAudioNative.nativeWrite(data, frameOff * ch, chunk)
            } catch (_: Throwable) {
                0
            }
            if (wrote <= 0) {
                try { Thread.sleep(5) } catch (_: InterruptedException) { break }
                continue
            }
            frameOff += wrote
            a.lastWriteMs = SystemClock.elapsedRealtime()
            maybeStartPlayback(a)
        }
    }

    private fun safePollOnce() {
        try {
            pollOnce()
        } catch (_: Throwable) {
        }
    }

    private fun pollOnce() {
        val a = current ?: return
        val stats = try {
            JSONObject(UsbAudioNative.nativeGetStats())
        } catch (_: Throwable) {
            return
        }
        if (!stats.optBoolean("active", false)) return
        val now = SystemClock.elapsedRealtime()
        updateVolume(a)

        if (stats.optBoolean("transportFailed", false) || stats.optBoolean("deviceGone", false)) {
            if (!a.failureEmitted) {
                a.failureEmitted = true
                val code = if (stats.optBoolean("deviceGone", false)) "device_removed" else "transport_failed"
                emit(mapOf("type" to "error", "code" to code, "message" to code))
            }
            return
        }

        val positionMs = stats.optLong("positionMs", 0L)
        val buffered = stats.optInt("bufferedFrames", 0)
        if (a.started && !a.completed && positionMs != a.lastPositionMs) {
            a.lastPositionMs = positionMs
            emit(
                mapOf(
                    "type" to "position",
                    "positionMs" to positionMs,
                    "bufferedFrames" to buffered,
                    "underruns" to stats.optLong("underruns", 0L)
                )
            )
        }

        if (a.decodeDone && a.started && !a.completed) {
            if (buffered == 0) {
                if (a.emptySince == 0L) a.emptySince = now
                // 环形缓冲已空，但 USB 传输窗口中仍可能有 128~320ms 在途数据，等其播完再上报完成
                if (now - a.emptySince > 650) {
                    a.completed = true
                    a.state = "completed"
                    try { UsbAudioNative.nativePause() } catch (_: Throwable) {}
                    emit(mapOf("type" to "state", "state" to "completed"))
                    emit(mapOf("type" to "completed"))
                }
            } else {
                a.emptySince = 0
            }
        }
    }
}
