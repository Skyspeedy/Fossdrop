// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.Manifest.permission.*
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothManager
import android.bluetooth.le.*
import android.content.*
import android.content.pm.PackageManager
import android.net.wifi.WpsInfo
import android.net.wifi.p2p.*
import android.os.*
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.NetworkInterface

// Activity-scoped, user-initiated experiments. No content or trust decisions
// pass through these APIs. The transport remains the normal IP listener.
@SuppressLint("MissingPermission")
class NearbyRadios(private val host: Activity, messenger: BinaryMessenger) {
    companion object {
        const val PERMISSION = 20245
        private val service = ParcelUuid.fromString("90458462-188a-4a2b-967a-b61e58ca8911")
    }

    private val bridge = MethodChannel(messenger, "org.fossdrop/radios")
    private val main = Handler(Looper.getMainLooper())
    private var pending: ((Boolean) -> Unit)? = null
    private var scanner: BluetoothLeScanner? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var scan: ScanCallback? = null
    private var beacon: AdvertiseCallback? = null
    private val timeout = Runnable { stopBle() }
    private var direct: Direct? = null

    init {
        bridge.setMethodCallHandler { call, reply ->
            try {
                when (call.method) {
                    "ble" -> {
                        val data = call.arguments as ByteArray
                        require(data.size == 10)
                        val permissions = if (Build.VERSION.SDK_INT >= 31)
                            arrayOf(BLUETOOTH_SCAN, BLUETOOTH_ADVERTISE, BLUETOOTH_CONNECT)
                        else arrayOf(ACCESS_COARSE_LOCATION, ACCESS_FINE_LOCATION)
                        authorize(permissions, reply) { startBle(data) }
                    }
                    "direct" -> {
                        val permissions = if (Build.VERSION.SDK_INT >= 33) arrayOf(NEARBY_WIFI_DEVICES)
                            else arrayOf(ACCESS_COARSE_LOCATION, ACCESS_FINE_LOCATION)
                        authorize(permissions, reply) {
                            if (direct == null) direct = Direct()
                            direct!!.discover()
                        }
                    }
                    "connect" -> {
                        requireNotNull(direct).connect(call.arguments as String)
                        reply.success(null)
                    }
                    "stopDirect" -> { stopDirect(); reply.success(null) }
                    "stopBle" -> { stopBle(); reply.success(null) }
                    else -> reply.notImplemented()
                }
            } catch (_: Exception) {
                reply.error("radio", "Radio unavailable", null)
            }
        }
    }

    private fun authorize(permissions: Array<String>, reply: MethodChannel.Result, start: () -> Unit) {
        check(pending == null)
        fun allowed() = permissions.all { host.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
        pending = { attached ->
            try {
                check(attached && allowed() && !host.isDestroyed)
                start()
                reply.success(null)
            } catch (_: Exception) {
                reply.error("radio", "Check hardware, permission and radio settings", null)
            }
        }
        if (allowed()) permissionResult() else host.requestPermissions(permissions, PERMISSION)
    }

    fun permissionResult() {
        val action = pending
        pending = null
        action?.invoke(true)
    }

    private fun startBle(data: ByteArray) {
        check(scan == null)
        val adapter = requireNotNull(host.getSystemService(BluetoothManager::class.java)?.adapter)
        val reader = requireNotNull(adapter.bluetoothLeScanner)
        val writer = requireNotNull(adapter.bluetoothLeAdvertiser)
        val listener = object : ScanCallback() {
            override fun onScanResult(type: Int, result: ScanResult) {
                if (scan !== this) return
                val bytes = result.scanRecord?.getServiceData(service) ?: return
                if (bytes.size == 10) bridge.invokeMethod("hint", bytes)
            }
            override fun onScanFailed(code: Int) {
                if (scan === this) stopBle("Bluetooth scan failed ($code).")
            }
        }
        val callback = object : AdvertiseCallback() {
            override fun onStartFailure(code: Int) {
                if (beacon === this) stopBle("Bluetooth advertising failed ($code).")
            }
        }
        scanner = reader
        advertiser = writer
        scan = listener
        beacon = callback
        try {
            val filter = ScanFilter.Builder().setServiceData(service, byteArrayOf()).build()
            reader.startScan(listOf(filter), ScanSettings.Builder().build(), listener)
            writer.startAdvertising(AdvertiseSettings.Builder().setConnectable(false)
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED).build(),
                AdvertiseData.Builder().addServiceData(service, data).build(), callback)
            main.postDelayed(timeout, 120000L)
        } catch (error: Exception) {
            stopBle()
            throw error
        }
    }

    fun stopBle(reason: String? = null) {
        if (scan == null) return
        main.removeCallbacks(timeout)
        scan?.let { runCatching { scanner?.stopScan(it) } }
        beacon?.let { runCatching { advertiser?.stopAdvertising(it) } }
        scan = null
        beacon = null
        scanner = null
        advertiser = null
        bridge.invokeMethod("bleStopped", reason)
    }

    private fun stopDirect(reason: String? = null) {
        val old = direct ?: return
        direct = null
        old.close()
        bridge.invokeMethod("directStopped", reason)
    }

    private inner class Direct : BroadcastReceiver() {
        val wifi = requireNotNull(host.getSystemService(WifiP2pManager::class.java))
        val channel: WifiP2pManager.Channel = requireNotNull(wifi.initialize(host, host.mainLooper) {
            if (direct === this) stopDirect("Wi-Fi Direct disconnected.")
        })
        var candidates = emptySet<String>()
        var connecting = false
        var connected = false
        var registered = false
        var existingGroup = false
        var firstCheck = true

        fun discover() {
            if (!registered) {
                val filter = IntentFilter().apply {
                    addAction(WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION)
                    addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
                }
                if (Build.VERSION.SDK_INT >= 33) host.registerReceiver(this, filter, Context.RECEIVER_NOT_EXPORTED)
                else host.registerReceiver(this, filter)
                registered = true
            }
            try {
                updateGroup()
                wifi.discoverPeers(channel, action("Searching for nearby Wi-Fi Direct devices…"))
            } catch (error: Exception) {
                stopDirect()
                throw error
            }
        }

        private fun action(message: String) = object : WifiP2pManager.ActionListener {
            override fun onSuccess() {
                if (direct === this@Direct && !connected) bridge.invokeMethod("status", message)
            }
            override fun onFailure(reason: Int) {
                if (direct === this@Direct && !connected) {
                    connecting = false
                    bridge.invokeMethod("status", "Wi-Fi Direct failed ($reason). Check Wi-Fi and Location, then retry.")
                }
            }
        }

        @Suppress("DEPRECATION")
        fun connect(address: String) {
            require(address in candidates && !connected && !connecting)
            val config = WifiP2pConfig().apply {
                deviceAddress = address
                wps.setup = WpsInfo.PBC
            }
            wifi.connect(channel, config, action("Confirm the Wi-Fi invitation on the other device."))
            connecting = true
        }

        override fun onReceive(context: Context, intent: Intent) {
            if (direct !== this) return
            try {
                if (intent.action == WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION) {
                    wifi.requestPeers(channel) { list ->
                        if (direct !== this || connected) return@requestPeers
                        val peers = list.deviceList.take(32).associate {
                            it.deviceAddress to it.deviceName.orEmpty().take(64)
                        }
                        candidates = peers.keys
                        bridge.invokeMethod("peers", peers)
                    }
                } else updateGroup()
            } catch (_: Exception) { stopDirect("Wi-Fi Direct unavailable.") }
        }

        private fun updateGroup() {
            wifi.requestConnectionInfo(channel) { info ->
                if (direct !== this) return@requestConnectionInfo
                if (firstCheck) existingGroup = info.groupFormed
                firstCheck = false
                if (!info.groupFormed) {
                    if (connected) stopDirect("Wi-Fi Direct disconnected.")
                    return@requestConnectionInfo
                }
                connected = true
                connecting = false
                try {
                    wifi.requestGroupInfo(channel) { group ->
                        if (direct !== this) return@requestGroupInfo
                        val local = runCatching {
                            NetworkInterface.getByName(group.getInterface()).inetAddresses.toList()
                                .filterIsInstance<Inet4Address>().firstOrNull()?.hostAddress
                        }.getOrNull()
                        bridge.invokeMethod("group", local ?: if (info.isGroupOwner)
                            info.groupOwnerAddress?.hostAddress else null)
                    }
                } catch (_: Exception) { stopDirect("Cannot read Wi-Fi Direct group.") }
            }
        }

        fun close() {
            if (registered) runCatching { host.unregisterReceiver(this) }
            runCatching { wifi.stopPeerDiscovery(channel, null) }
            if (connecting) runCatching { wifi.cancelConnect(channel, null) }
            if (connected && !existingGroup) runCatching { wifi.removeGroup(channel, null) }
            if (Build.VERSION.SDK_INT >= 27) runCatching { channel.close() }
        }
    }

    fun close(current: Boolean) {
        pending?.invoke(false)
        pending = null
        stopBle()
        stopDirect()
        if (current) bridge.setMethodCallHandler(null)
    }
}
