package com.justwriteapps.shelfd

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.nio.charset.StandardCharsets
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicBoolean

class CastDiscoveryHandler(context: Context) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val activeCleanups = mutableSetOf<() -> Unit>()

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "discoverDevices" -> {
                val rawTimeout = call.argument<Number>("timeoutMs")?.toLong() ?: DEFAULT_TIMEOUT_MS
                val timeoutMs = rawTimeout.coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)
                discoverDevices(timeoutMs, result)
            }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        mainHandler.post {
            val copy = activeCleanups.toList()
            activeCleanups.clear()
            copy.forEach { it() }
        }
    }

    private fun discoverDevices(timeoutMs: Long, result: MethodChannel.Result) {
        val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
        if (nsdManager == null) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }

        val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        val multicastLock = runCatching {
            wifiManager?.createMulticastLock("shelfd_cast_mdns")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        }.getOrNull()

        val finished = AtomicBoolean(false)
        val devicesById = LinkedHashMap<String, Map<String, Any?>>()
        val pendingQueue = ArrayDeque<NsdServiceInfo>()
        val seenServices = mutableSetOf<String>()
        var resolving = false
        var resolveWatchdog: Runnable? = null
        var discoveryListener: NsdManager.DiscoveryListener? = null
        var finishRunnable: Runnable? = null
        var cleanupRef: (() -> Unit)? = null

        fun finish() {
            if (!finished.compareAndSet(false, true)) return
            mainHandler.post {
                finishRunnable?.let { mainHandler.removeCallbacks(it) }
                resolveWatchdog?.let { mainHandler.removeCallbacks(it) }
                resolveWatchdog = null
                discoveryListener?.let { listener ->
                    runCatching { nsdManager.stopServiceDiscovery(listener) }
                }
                discoveryListener = null
                pendingQueue.clear()
                runCatching {
                    if (multicastLock?.isHeld == true) {
                        multicastLock.release()
                    }
                }
                cleanupRef?.let { activeCleanups.remove(it) }
                result.success(devicesById.values.toList())
            }
        }

        cleanupRef = { finish() }
        cleanupRef?.let { activeCleanups.add(it) }

        fun recordResolvedService(serviceInfo: NsdServiceInfo) {
            val host = extractIPv4Host(serviceInfo) ?: return
            val port = if (serviceInfo.port > 0) serviceInfo.port else DEFAULT_CAST_PORT
            val attrs = parseAttributes(serviceInfo)
            val id = attrs["id"]?.takeIf { it.isNotBlank() } ?: "$host:$port"
            val name = attrs["fn"]?.takeIf { it.isNotBlank() }
                ?: serviceInfo.serviceName.orEmpty().ifBlank { id }
            val model = attrs["md"].orEmpty()
            val (hasVideo, hasAudio) = parseCapabilities(attrs["ca"])

            devicesById[id] = mapOf(
                "id" to id,
                "name" to name,
                "model" to model,
                "host" to host,
                "port" to port,
                "has_video" to hasVideo,
                "has_audio" to hasAudio,
                "is_local" to true,
            )
        }

        fun resolveNext() {
            if (finished.get() || resolving) return
            val nextInfo = pendingQueue.pollFirst() ?: return
            resolving = true

            val itemDone = AtomicBoolean(false)
            fun advance() {
                if (!itemDone.compareAndSet(false, true)) return
                mainHandler.post {
                    resolveWatchdog?.let { mainHandler.removeCallbacks(it) }
                    resolveWatchdog = null
                    resolving = false
                    resolveNext()
                }
            }

            val watchdog = Runnable { advance() }
            resolveWatchdog = watchdog
            mainHandler.postDelayed(watchdog, RESOLVE_TIMEOUT_MS)

            val resolveListener = object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    advance()
                }

                override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                    mainHandler.post {
                        if (!finished.get()) {
                            recordResolvedService(serviceInfo)
                        }
                    }
                    advance()
                }
            }

            try {
                @Suppress("DEPRECATION")
                nsdManager.resolveService(nextInfo, resolveListener)
            } catch (_: Throwable) {
                advance()
            }
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                val type = serviceInfo.serviceType.orEmpty().lowercase()
                if (!type.contains("_googlecast._tcp")) return
                mainHandler.post {
                    if (finished.get()) return@post
                    val svcName = serviceInfo.serviceName.orEmpty()
                    if (svcName.isNotEmpty() && !seenServices.add(svcName)) return@post
                    pendingQueue.addLast(serviceInfo)
                    resolveNext()
                }
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}

            override fun onDiscoveryStopped(serviceType: String) {}

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                finish()
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = listener

        finishRunnable = Runnable { finish() }
        mainHandler.postDelayed(finishRunnable!!, timeoutMs)

        try {
            nsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Throwable) {
            finish()
        }
    }

    private fun extractIPv4Host(serviceInfo: NsdServiceInfo): String? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val hostAddrs = runCatching { serviceInfo.hostAddresses }.getOrNull()
            if (!hostAddrs.isNullOrEmpty()) {
                val v4 = hostAddrs.firstOrNull { it is Inet4Address && !it.isLinkLocalAddress }
                    ?: hostAddrs.firstOrNull { it is Inet4Address }
                val raw = v4?.hostAddress?.substringBefore('%')?.trim()
                if (!raw.isNullOrEmpty()) return raw
            }
        }
        @Suppress("DEPRECATION")
        val legacyHost = serviceInfo.host
        if (legacyHost is Inet4Address) {
            return legacyHost.hostAddress?.substringBefore('%')?.trim()?.takeIf { it.isNotEmpty() }
        }
        val raw = legacyHost?.hostAddress?.substringBefore('%')?.trim()
        return raw?.takeIf { it.isNotEmpty() && !it.contains(':') }
    }

    private fun parseAttributes(serviceInfo: NsdServiceInfo): Map<String, String> {
        val rawAttrs = runCatching { serviceInfo.attributes }.getOrNull() ?: return emptyMap()
        val parsed = HashMap<String, String>(rawAttrs.size)
        for ((key, value) in rawAttrs) {
            if (value == null) continue
            val decoded = runCatching { String(value, StandardCharsets.UTF_8) }.getOrNull()
            if (decoded != null) {
                parsed[key] = decoded
            }
        }
        return parsed
    }

    private fun parseCapabilities(raw: String?): Pair<Boolean, Boolean> {
        if (raw.isNullOrBlank()) return Pair(false, true)
        val bits = raw.trim().toIntOrNull() ?: return Pair(false, true)
        val hasVideo = (bits and CAP_VIDEO_OUT) != 0
        val hasAudio = (bits and CAP_AUDIO_OUT) != 0 || hasVideo
        return Pair(hasVideo, hasAudio)
    }

    companion object {
        const val CHANNEL_NAME = "com.justwriteapps.shelfd/cast_discovery"
        private const val SERVICE_TYPE = "_googlecast._tcp."
        private const val DEFAULT_TIMEOUT_MS = 1800L
        private const val MIN_TIMEOUT_MS = 400L
        private const val MAX_TIMEOUT_MS = 8000L
        private const val RESOLVE_TIMEOUT_MS = 600L
        private const val DEFAULT_CAST_PORT = 8009
        private const val CAP_VIDEO_OUT = 1 shl 0
        private const val CAP_AUDIO_OUT = 1 shl 2
    }
}
