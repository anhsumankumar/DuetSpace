package com.chalo.display.chalo_display

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.view.WindowManager
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "com.chalo.display/stream"
        private const val EVENT_CHANNEL = "com.chalo.display/events"
    }

    private var streamEngine: DisplayStreamEngine? = null
    private var eventSink: EventChannel.EventSink? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        streamEngine = DisplayStreamEngine(flutterEngine.renderer) { event ->
            eventSink?.success(event)
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            }
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "prepareTexture" -> {
                    val texId = streamEngine?.prepareTexture() ?: -1L
                    result.success(texId)
                }
                "connect" -> {
                    val host = call.argument<String>("host") ?: ""
                    val port = call.argument<Int>("port") ?: 47891
                    val deviceName = call.argument<String>("deviceName") ?: Build.MODEL
                    val monitorId = call.argument<Int>("monitorId")
                    val fps = call.argument<Int>("fps") ?: 60
                    val bitrate = call.argument<Int>("bitrate") ?: 8_000_000
                    val maxWidth = call.argument<Int>("maxWidth") ?: 1920
                    val maxHeight = call.argument<Int>("maxHeight") ?: 1080
                    streamEngine?.connect(host, port, deviceName, monitorId, fps, bitrate, maxWidth, maxHeight)
                    result.success(true)
                }
                "sendJson" -> {
                    @Suppress("UNCHECKED_CAST")
                    val payload = call.argument<Map<String, Any?>>("payload")
                    if (payload != null) {
                        streamEngine?.sendJson(payload)
                    }
                    result.success(true)
                }
                "disconnect" -> {
                    streamEngine?.disconnect(emitDisconnect = false)
                    result.success(true)
                }
                "setStreamingMode" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    applyStreamingWindowMode(enabled)
                    result.success(true)
                }
                "setMulticastLock" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    toggleMulticastLock(enabled)
                    result.success(true)
                }
                "getDeviceInfo" -> {
                    result.success(
                        mapOf(
                            "model" to Build.MODEL,
                            "manufacturer" to Build.MANUFACTURER,
                            "filesDir" to filesDir.absolutePath,
                        )
                    )
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun applyStreamingWindowMode(enabled: Boolean) {
        runOnUiThread {
            if (enabled) {
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                WindowCompat.setDecorFitsSystemWindows(window, false)
                val controller = WindowInsetsControllerCompat(window, window.decorView)
                controller.systemBarsBehavior =
                    WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                controller.hide(WindowInsetsCompat.Type.systemBars())
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                WindowCompat.setDecorFitsSystemWindows(window, true)
                val controller = WindowInsetsControllerCompat(window, window.decorView)
                controller.show(WindowInsetsCompat.Type.systemBars())
            }
        }
    }

    private fun toggleMulticastLock(enabled: Boolean) {
        try {
            if (enabled) {
                if (multicastLock == null) {
                    val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    multicastLock = wifi?.createMulticastLock("chalo_display_discovery")?.apply {
                        setReferenceCounted(false)
                    }
                }
                if (multicastLock?.isHeld == false) {
                    multicastLock?.acquire()
                }
            } else {
                if (multicastLock?.isHeld == true) {
                    multicastLock?.release()
                }
            }
        } catch (_: Throwable) {
        }
    }

    override fun onDestroy() {
        toggleMulticastLock(false)
        streamEngine?.dispose()
        super.onDestroy()
    }
}
