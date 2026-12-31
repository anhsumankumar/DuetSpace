package com.chalo.display.chalo_display

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.view.TextureRegistry
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * Native TCP H.264 stream receiver + hardware MediaCodec decoder rendering straight to a
 * Flutter SurfaceProducer GPU texture with zero intermediate Dart frame copies.
 */
class DisplayStreamEngine(
    private val textureRegistry: TextureRegistry,
    private val onEvent: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val MSG_JSON = 1
        private const val MSG_VIDEO_FRAME = 2
        private const val MSG_CODEC_CONFIG = 3
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var producer: TextureRegistry.SurfaceProducer? = null
    @Volatile
    private var surface: Surface? = null

    private val sessionSeq = AtomicLong(0)
    private val running = AtomicBoolean(false)
    private var socket: Socket? = null
    private val sendQueue = LinkedBlockingQueue<ByteArray>(256)

    private var codec: MediaCodec? = null
    private val codecLock = Any()
    private var configuredWidth = 1920
    private var configuredHeight = 1080
    private var pendingConfig: ByteArray? = null

    private var readerThread: Thread? = null
    private var writerThread: Thread? = null
    private var outputThread: Thread? = null

    private val renderedFrames = AtomicInteger(0)
    private val rxBytes = AtomicLong(0)
    private var lastStatsTimeMs = 0L

    fun prepareTexture(): Long {
        if (producer == null) {
            val p = textureRegistry.createSurfaceProducer()
            p.setSize(configuredWidth, configuredHeight)
            p.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    val newSurface = p.getSurface()
                    val cfgToApply: ByteArray?
                    val w: Int
                    val h: Int
                    synchronized(codecLock) {
                        surface = newSurface
                        val c = codec
                        if (c != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            try {
                                c.setOutputSurface(newSurface)
                            } catch (_: Throwable) {
                            }
                            cfgToApply = null
                            w = configuredWidth
                            h = configuredHeight
                        } else {
                            cfgToApply = pendingConfig
                            w = configuredWidth
                            h = configuredHeight
                        }
                    }
                    if (cfgToApply != null && running.get()) {
                        initOrReconfigureCodec(cfgToApply, w, h, sessionSeq.get())
                    }
                }

                override fun onSurfaceCleanup() {
                    synchronized(codecLock) {
                        surface = null
                    }
                }
            })
            producer = p
            surface = p.getSurface()
        }
        return producer!!.id()
    }

    fun connect(
        host: String,
        port: Int,
        deviceName: String,
        monitorId: Int?,
        fps: Int,
        bitrate: Int,
        maxWidth: Int,
        maxHeight: Int,
    ) {
        disconnect(emitDisconnect = false)
        prepareTexture()
        val sessionId = sessionSeq.incrementAndGet()
        running.set(true)
        renderedFrames.set(0)
        rxBytes.set(0)
        lastStatsTimeMs = System.currentTimeMillis()

        readerThread = Thread({
            runNetworkLoop(sessionId, host, port, deviceName, monitorId, fps, bitrate, maxWidth, maxHeight)
        }, "ChaloStreamReader-$sessionId").apply { start() }
    }

    fun sendJson(jsonMap: Map<String, Any?>) {
        if (!running.get()) return
        try {
            val jsonBytes = JSONObject(jsonMap).toString().toByteArray(Charsets.UTF_8)
            val framed = ByteBuffer.allocate(4 + jsonBytes.size)
                .order(ByteOrder.BIG_ENDIAN)
                .putInt(jsonBytes.size)
                .put(jsonBytes)
                .array()
            if (!sendQueue.offer(framed)) {
                sendQueue.poll()
                sendQueue.offer(framed)
            }
        } catch (_: Throwable) {
        }
    }

    fun disconnect(emitDisconnect: Boolean = true) {
        sessionSeq.incrementAndGet()
        val wasRunning = running.getAndSet(false)
        sendQueue.clear()
        try {
            socket?.close()
        } catch (_: Throwable) {
        }
        socket = null

        releaseCodec()
        pendingConfig = null

        if (emitDisconnect && wasRunning) {
            emitMain(mapOf("event" to "disconnected", "reason" to "Disconnected"))
        }
    }

    fun dispose() {
        disconnect(emitDisconnect = false)
        mainHandler.post {
            try {
                producer?.release()
            } catch (_: Throwable) {
            }
            producer = null
            surface = null
        }
    }

    private fun runNetworkLoop(
        sessionId: Long,
        host: String,
        port: Int,
        deviceName: String,
        monitorId: Int?,
        fps: Int,
        bitrate: Int,
        maxWidth: Int,
        maxHeight: Int,
    ) {
        var disconnectReason = "Connection closed"
        var localSock: Socket? = null
        try {
            val sock = Socket()
            sock.tcpNoDelay = true
            sock.receiveBufferSize = 262_144
            sock.connect(InetSocketAddress(host, port), 4500)
            if (sessionId != sessionSeq.get()) {
                sock.close()
                return
            }
            localSock = sock
            socket = sock

            writerThread = Thread(
                { runWriterLoop(sessionId, sock.getOutputStream()) },
                "ChaloStreamWriter-$sessionId"
            ).apply { start() }

            val hello = mutableMapOf<String, Any?>(
                "type" to "hello",
                "device" to deviceName,
                "fps" to fps,
                "bitrate" to bitrate,
                "maxWidth" to maxWidth,
                "maxHeight" to maxHeight,
            )
            if (monitorId != null) {
                hello["monitorId"] = monitorId
            }
            sendJson(hello)
            emitMain(mapOf("event" to "connected", "host" to host, "port" to port))

            val dis = DataInputStream(BufferedInputStream(sock.getInputStream(), 65536))
            val header = ByteArray(13)
            var scratch = ByteArray(262_144)

            while (running.get() && sessionId == sessionSeq.get()) {
                dis.readFully(header)
                val hdrBuf = ByteBuffer.wrap(header).order(ByteOrder.BIG_ENDIAN)
                val msgType = hdrBuf.get().toInt() and 0xFF
                val length = hdrBuf.getInt()
                val timestampUs = hdrBuf.getLong()

                if (length < 0 || length > 16 * 1024 * 1024) {
                    disconnectReason = "Invalid frame length ($length)"
                    break
                }
                if (scratch.size < length) {
                    scratch = ByteArray(length)
                }
                dis.readFully(scratch, 0, length)
                rxBytes.addAndGet((13 + length).toLong())

                when (msgType) {
                    MSG_JSON -> {
                        val text = String(scratch, 0, length, Charsets.UTF_8)
                        handleServerJson(text, sessionId)
                    }
                    MSG_CODEC_CONFIG -> {
                        val cfgCopy = scratch.copyOf(length)
                        pendingConfig = cfgCopy
                        initOrReconfigureCodec(cfgCopy, configuredWidth, configuredHeight, sessionId)
                    }
                    MSG_VIDEO_FRAME -> {
                        feedVideoFrame(scratch, length, timestampUs, isCodecConfig = false)
                    }
                }
                maybeEmitStats()
            }
        } catch (t: Throwable) {
            if (running.get() && sessionId == sessionSeq.get()) {
                disconnectReason = t.message ?: "Network error"
            }
        } finally {
            try {
                localSock?.close()
            } catch (_: Throwable) {
            }
            if (sessionId == sessionSeq.get()) {
                val stillRunning = running.getAndSet(false)
                sendQueue.clear()
                socket = null
                releaseCodec()
                if (stillRunning) {
                    emitMain(mapOf("event" to "disconnected", "reason" to disconnectReason))
                }
            }
        }
    }

    private fun runWriterLoop(sessionId: Long, out: OutputStream) {
        try {
            while (running.get() && sessionId == sessionSeq.get()) {
                val packet = sendQueue.take()
                out.write(packet)
                out.flush()
            }
        } catch (_: Throwable) {
        }
    }

    private fun handleServerJson(raw: String, sessionId: Long) {
        try {
            val obj = JSONObject(raw)
            val mtype = obj.optString("type", "")
            if (mtype == "hello_ack") {
                val sw = obj.optInt("streamWidth", configuredWidth)
                val sh = obj.optInt("streamHeight", configuredHeight)
                val sizeChanged = (sw != configuredWidth || sh != configuredHeight)
                configuredWidth = sw
                configuredHeight = sh
                mainHandler.post {
                    producer?.setSize(sw, sh)
                }
                val cfg = pendingConfig
                if (sizeChanged && cfg != null) {
                    initOrReconfigureCodec(cfg, sw, sh, sessionId)
                }
            }
            emitMain(mapOf("event" to "json", "payload" to raw))
        } catch (_: Throwable) {
        }
    }

    private fun initOrReconfigureCodec(csdAnnexB: ByteArray, width: Int, height: Int, sessionId: Long) {
        synchronized(codecLock) {
            if (sessionId != sessionSeq.get()) return
            val targetSurface = surface ?: return
            releaseCodecInternal()
            try {
                val decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
                format.setByteBuffer("csd-0", ByteBuffer.wrap(csdAnnexB))
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
                try {
                    format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                } catch (_: Throwable) {
                }

                try {
                    decoder.configure(format, targetSurface, null, 0)
                } catch (_: Throwable) {
                    val safeFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
                    safeFormat.setByteBuffer("csd-0", ByteBuffer.wrap(csdAnnexB))
                    decoder.configure(safeFormat, targetSurface, null, 0)
                }
                decoder.start()
                codec = decoder
                startOutputLoop(decoder, sessionId)

                feedVideoFrameInternal(decoder, csdAnnexB, csdAnnexB.size, 0L, isCodecConfig = true)
            } catch (t: Throwable) {
                emitMain(mapOf("event" to "error", "message" to "Decoder init failed: ${t.message}"))
            }
        }
    }

    private fun feedVideoFrame(data: ByteArray, length: Int, tsUs: Long, isCodecConfig: Boolean) {
        val c = codec ?: return
        feedVideoFrameInternal(c, data, length, tsUs, isCodecConfig)
    }

    private fun feedVideoFrameInternal(
        decoder: MediaCodec,
        data: ByteArray,
        length: Int,
        tsUs: Long,
        isCodecConfig: Boolean,
    ) {
        try {
            val inIdx = decoder.dequeueInputBuffer(15_000)
            if (inIdx >= 0) {
                val inBuf = decoder.getInputBuffer(inIdx) ?: return
                inBuf.clear()
                val copyLen = minOf(length, inBuf.capacity())
                inBuf.put(data, 0, copyLen)
                val flags = if (isCodecConfig) MediaCodec.BUFFER_FLAG_CODEC_CONFIG else 0
                decoder.queueInputBuffer(inIdx, 0, copyLen, tsUs, flags)
            }
        } catch (_: Throwable) {
        }
    }

    private fun startOutputLoop(decoder: MediaCodec, sessionId: Long) {
        outputThread = Thread({
            val info = MediaCodec.BufferInfo()
            while (running.get() && sessionId == sessionSeq.get()) {
                synchronized(codecLock) {
                    if (codec !== decoder) return@Thread
                }
                try {
                    val outIdx = decoder.dequeueOutputBuffer(info, 10_000)
                    if (outIdx >= 0) {
                        val render = info.size > 0
                        decoder.releaseOutputBuffer(outIdx, render)
                        if (render) {
                            renderedFrames.incrementAndGet()
                        }
                    } else if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val fmt = decoder.outputFormat
                        val w = fmt.getInteger(MediaFormat.KEY_WIDTH)
                        val h = fmt.getInteger(MediaFormat.KEY_HEIGHT)
                        if (w > 0 && h > 0) {
                            configuredWidth = w
                            configuredHeight = h
                            mainHandler.post {
                                producer?.setSize(w, h)
                            }
                            emitMain(mapOf("event" to "format", "width" to w, "height" to h))
                        }
                    }
                } catch (_: IllegalStateException) {
                    break
                } catch (_: Throwable) {
                }
            }
        }, "ChaloDecoderOut-$sessionId").apply { start() }
    }

    private fun releaseCodec() {
        synchronized(codecLock) {
            releaseCodecInternal()
        }
    }

    private fun releaseCodecInternal() {
        val c = codec
        codec = null
        if (c != null) {
            try {
                c.stop()
            } catch (_: Throwable) {
            }
            try {
                c.release()
            } catch (_: Throwable) {
            }
        }
    }

    private fun maybeEmitStats() {
        val now = System.currentTimeMillis()
        val elapsed = now - lastStatsTimeMs
        if (elapsed >= 1000L) {
            val frames = renderedFrames.getAndSet(0)
            val bytes = rxBytes.getAndSet(0)
            lastStatsTimeMs = now
            val fps = frames * 1000.0 / elapsed.coerceAtLeast(1)
            val kbps = (bytes * 8L) / elapsed.coerceAtLeast(1)
            emitMain(
                mapOf(
                    "event" to "stats",
                    "fps" to fps,
                    "kbps" to kbps,
                    "width" to configuredWidth,
                    "height" to configuredHeight,
                )
            )
        }
    }

    private fun emitMain(data: Map<String, Any?>) {
        mainHandler.post {
            onEvent(data)
        }
    }
}
