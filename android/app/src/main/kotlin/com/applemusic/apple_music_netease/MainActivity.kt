package com.applemusic.apple_music_netease

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// 继承 AudioServiceFragmentActivity：既满足 FlutterFragmentActivity 的要求，
// 也让 audio_service 能在应用退到后台 / 锁屏时继续持有同一个 FlutterEngine，
// 从而让通知栏与系统媒体控件（控制中心）持续控制播放。
class MainActivity : AudioServiceFragmentActivity() {

    companion object {
        private const val NETWORK_CHANNEL = "com.applemusic.apple_music_netease/network"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 给 Dart 侧提供当前网络类型，用于选择 WiFi / 流量的默认音质。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NETWORK_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "getNetworkType") {
                    result.success(currentNetworkType())
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun currentNetworkType(): String {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val network = cm?.activeNetwork
            val caps = if (network != null) cm?.getNetworkCapabilities(network) else null
            when {
                caps == null -> "other"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "wifi"
                else -> "other"
            }
        } catch (e: Exception) {
            "other"
        }
    }
}
