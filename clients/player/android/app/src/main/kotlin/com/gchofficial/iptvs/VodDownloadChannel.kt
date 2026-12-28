package com.gchofficial.iptvs

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class VodDownloadChannel(private val context: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "iptvs/vod_downloads")
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private var callback: ConnectivityManager.NetworkCallback? = null

    init {
        VodDownloadService.onBackgroundTimeout = { channel.invokeMethod("backgroundTimeout", null) }
        VodDownloadService.onPauseDownload = { id -> channel.invokeMethod("pause", id) }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "watchWifi" -> result.success(watchWifi(call.arguments == true))
                "progress" -> {
                    VodDownloadService.running?.update(call.arguments as Map<*, *>)
                    result.success(null)
                }
                "start" -> {
                    requestNotificationPermission()
                    VodDownloadService.start(context, call.arguments == "pl", result)
                }
                "stop" -> {
                    VodDownloadService.stop(context)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun openDownloads() = channel.invokeMethod("openDownloads", null)

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || !context.hasWindowFocus()) return
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return
        val preferences = context.getPreferences(Context.MODE_PRIVATE)
        if (preferences.getBoolean("vod_notification_requested", false)) return
        try {
            context.requestPermissions(arrayOf(permission), 8404)
            preferences.edit().putBoolean("vod_notification_requested", true).apply()
        } catch (_: RuntimeException) {
            // Android can run a foreground service without notification drawer permission.
        }
    }

    private fun watchWifi(enabled: Boolean): Boolean {
        if (!enabled) {
            callback?.let(connectivity::unregisterNetworkCallback)
            callback = null
            return false
        }
        try {
            if (callback == null) {
                val listener = object : ConnectivityManager.NetworkCallback() {
                    override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                        if (callback === this) channel.invokeMethod("wifiChanged", isWifi(capabilities))
                    }

                    override fun onLost(network: Network) {
                        if (callback === this) channel.invokeMethod("wifiChanged", false)
                    }
                }
                connectivity.registerDefaultNetworkCallback(listener, Handler(Looper.getMainLooper()))
                callback = listener
            }
            return isWifi(connectivity.activeNetwork?.let(connectivity::getNetworkCapabilities))
        } catch (_: RuntimeException) {
            return false
        }
    }

    private fun isWifi(capabilities: NetworkCapabilities?): Boolean =
        capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true &&
            !capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)

    fun dispose() {
        VodDownloadService.onBackgroundTimeout = null
        VodDownloadService.onPauseDownload = null
        channel.setMethodCallHandler(null)
        watchWifi(false)
        VodDownloadService.stop(context)
    }
}
