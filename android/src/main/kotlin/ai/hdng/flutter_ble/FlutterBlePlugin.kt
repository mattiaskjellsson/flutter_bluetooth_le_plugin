package ai.hdng.flutter_ble

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanRecord
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import android.util.Log

private val CLIENT_CHARACTERISTIC_CONFIG_UUID =
    UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

private const val TAG = "FlutterBlePlugin"

/** FlutterBlePlugin */
class FlutterBlePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private lateinit var channel: MethodChannel
    private lateinit var scanEventChannel: EventChannel
    private lateinit var connectionStateEventChannel: EventChannel
    private lateinit var notificationEventChannel: EventChannel

    private var scanSink: EventChannel.EventSink? = null
    private var connectionStateSink: EventChannel.EventSink? = null
    private var notificationSink: EventChannel.EventSink? = null

    private var context: Context? = null
    private var activity: Activity? = null
    private var bluetoothAdapter: BluetoothAdapter? = null
    private var bluetoothLeScanner: android.bluetooth.le.BluetoothLeScanner? = null
    private var scanCallback: ScanCallback? = null

    // Permission request handling
    private val permissionRequestCode = java.util.concurrent.atomic.AtomicInteger(1000)
    private val pendingPermissionResults = ConcurrentHashMap<Int, MethodChannel.Result>()

    // Use concurrent maps to avoid races between GATT callbacks and method channel threads.
    private val gattConnections = ConcurrentHashMap<String, BluetoothGatt>()
    private val connectResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val discoverResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val readResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val writeResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val notifyResults = ConcurrentHashMap<String, MethodChannel.Result>()

    // Track write-in-progress per request key to prevent concurrent writes to same characteristic
    private val writeInProgress = ConcurrentHashMap<String, Boolean>()

    // Track closed GATTs to avoid double-closing
    private val closedGatts = ConcurrentHashMap<String, Boolean>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        val bluetoothManager =
            context?.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        bluetoothAdapter = bluetoothManager?.adapter
        bluetoothLeScanner = bluetoothAdapter?.bluetoothLeScanner

        channel = MethodChannel(binding.binaryMessenger, "flutter_ble")
        channel.setMethodCallHandler(this)

        scanEventChannel = EventChannel(binding.binaryMessenger, "flutter_ble/scan")
        scanEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                scanSink = events
            }

            override fun onCancel(arguments: Any?) {
                scanSink = null
            }
        })

        connectionStateEventChannel =
            EventChannel(binding.binaryMessenger, "flutter_ble/connection_state")
        connectionStateEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                connectionStateSink = events
            }

            override fun onCancel(arguments: Any?) {
                connectionStateSink = null
            }
        })

        notificationEventChannel =
            EventChannel(binding.binaryMessenger, "flutter_ble/notifications")
        notificationEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                notificationSink = events
            }

            override fun onCancel(arguments: Any?) {
                notificationSink = null
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopScan()
        gattConnections.keys.forEach { safeCloseGatt(it) }
        gattConnections.clear()
        closedGatts.clear()
        channel.setMethodCallHandler(null)
        scanEventChannel.setStreamHandler(null)
        connectionStateEventChannel.setStreamHandler(null)
        notificationEventChannel.setStreamHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getPlatformVersion" -> {
                result.success("Android ${Build.VERSION.RELEASE}")
            }
            "startScan" -> {
                if (!hasPermissions()) {
                    result.error("permission_required", "Required Bluetooth permissions are not granted.", null)
                } else {
                    startScan(call.arguments as? Map<String, Any?>, result)
                }
            }
            "stopScan" -> {
                stopScan()
                result.success(null)
            }
            "requestPermissions" -> {
                requestPermissions(result)
            }
            "checkPermissions" -> {
                result.success(hasPermissions())
            }
            "connect" -> {
                connect(call.arguments as? Map<String, Any?>, result)
            }
            "disconnect" -> {
                disconnect(call.arguments as? Map<String, Any?>, result)
            }
            "discoverServices" -> {
                discoverServices(call.arguments as? Map<String, Any?>, result)
            }
            "readCharacteristic" -> {
                readCharacteristic(call.arguments as? Map<String, Any?>, result)
            }
            "writeCharacteristic" -> {
                writeCharacteristic(call.arguments as? Map<String, Any?>, result)
            }
            "setNotification" -> {
                setNotification(call.arguments as? Map<String, Any?>, result)
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    private fun startScan(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        if (bluetoothLeScanner == null) {
            result.error("bluetooth_not_available", "Bluetooth is not available.", null)
            return
        }

        if (bluetoothAdapter?.isEnabled != true) {
            result.error("bluetooth_off", "Bluetooth adapter is turned off.", null)
            return
        }

        if (scanCallback != null) {
            stopScan()
        }

        Log.d(TAG, "Starting BLE scan with serviceUuids=${serviceUuids}")

        val serviceUuids = (arguments?.get("serviceUuids") as? List<*>)
            ?.filterIsInstance<String>()
            ?.mapNotNull { uuidString ->
                try {
                    UUID.fromString(uuidString)
                } catch (exception: IllegalArgumentException) {
                    null
                }
            }

        val filters = serviceUuids?.map { serviceUuid ->
            ScanFilter.Builder()
                .setServiceUuid(android.os.ParcelUuid(serviceUuid))
                .build()
        } ?: emptyList()

        scanCallback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val scanRecord = result.scanRecord
                scanSink?.success(sendScanResult(result.device, result.rssi, scanRecord))
            }

            override fun onScanFailed(errorCode: Int) {
                scanSink?.error(
                    "scan_failed",
                    "Scan failed with error code $errorCode",
                    null,
                )
            }
        }

        bluetoothLeScanner?.startScan(filters, ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), scanCallback)
        result.success(null)
    }

    private fun stopScan() {
        scanCallback?.let {
            bluetoothLeScanner?.stopScan(it)
            scanCallback = null
            Log.d(TAG, "Stopped BLE scan")
        }
    }

    private fun connect(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        val deviceId = arguments?.get("deviceId") as? String
        val adapter = bluetoothAdapter
        if (deviceId == null || adapter == null) {
            result.error("invalid_arguments", "Device ID or Bluetooth adapter is unavailable.", null)
            return
        }

        val device: BluetoothDevice = try {
            adapter.getRemoteDevice(deviceId)
        } catch (exception: IllegalArgumentException) {
            result.error("invalid_device_id", "Device ID is not valid.", null)
            return
        }

        sendConnectionState(deviceId, "connecting")
        connectResults[deviceId] = result
        // Close any previous connection for this device safely before connecting
        gattConnections[deviceId]?.let {
            safeCloseGatt(deviceId)
        }
        Log.d(TAG, "Connecting to device $deviceId")
        gattConnections[deviceId] = device.connectGatt(context, false, object : BluetoothGattCallback() {
            override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
                val id = gatt.device.address
                when (newState) {
                    BluetoothGatt.STATE_CONNECTED -> {
                        sendConnectionState(id, "connected")
                        connectResults.remove(id)?.success(null)
                    }
                    BluetoothGatt.STATE_DISCONNECTED -> {
                        // Report disconnected, resolve any pending connect result as an error,
                        // and clean up the GATT connection to avoid resource leaks.
                        sendConnectionState(id, "disconnected")
                        connectResults.remove(id)?.error(
                            "connection_failed",
                            "Disconnected while attempting connection.",
                            null,
                        )

                        // Close and remove connection if still present
                        safeCloseGatt(id)

                        // Clean up any pending request results for this device
                        Log.d(TAG, "Device $id disconnected; cleaned up pending requests")
                        val prefix = "$id|"
                        discoverResults.remove(getRequestKey(id, "discoverServices", ""))
                        readResults.keys.filter { it.startsWith(prefix) }.forEach { readResults.remove(it) }
                        writeResults.keys.filter { it.startsWith(prefix) }.forEach { writeResults.remove(it) }
                        notifyResults.keys.filter { it.startsWith(prefix) }.forEach { notifyResults.remove(it) }
                    }
                }
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
                val requestKey = getRequestKey(gatt.device.address, "discoverServices", "")
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    discoverResults.remove(requestKey)?.success(createServices(gatt.services))
                } else {
                    discoverResults.remove(requestKey)?.error(
                        "discover_failed",
                        "Service discovery failed with status $status",
                        null,
                    )
                }
            }

            override fun onCharacteristicRead(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                status: Int,
            ) {
                val requestKey = getRequestKey(
                    gatt.device.address,
                    characteristic.service.uuid.toString(),
                    characteristic.uuid.toString(),
                )
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    readResults.remove(requestKey)?.success(characteristic.value?.toList() ?: emptyList<Int>())
                } else {
                    readResults.remove(requestKey)?.error(
                        "read_failed",
                        "Characteristic read failed with status $status",
                        null,
                    )
                }
            }

            override fun onCharacteristicWrite(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                status: Int,
            ) {
                val requestKey = getRequestKey(
                    gatt.device.address,
                    characteristic.service.uuid.toString(),
                    characteristic.uuid.toString(),
                )
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    writeResults.remove(requestKey)?.success(null)
                } else {
                    writeResults.remove(requestKey)?.error(
                        "write_failed",
                        "Characteristic write failed with status $status",
                        null,
                    )
                }
                // Clear write-in-progress flag for the characteristic
                writeInProgress.remove(requestKey)
                Log.d(TAG, "Write completed for $requestKey with status $status")
            }

            override fun onDescriptorWrite(
                gatt: BluetoothGatt,
                descriptor: BluetoothGattDescriptor,
                status: Int,
            ) {
                if (descriptor.uuid == CLIENT_CHARACTERISTIC_CONFIG_UUID) {
                    val requestKey = getRequestKey(
                        gatt.device.address,
                        descriptor.characteristic.service.uuid.toString(),
                        descriptor.characteristic.uuid.toString(),
                    )
                    if (status == BluetoothGatt.GATT_SUCCESS) {
                        notifyResults.remove(requestKey)?.success(null)
                    } else {
                        notifyResults.remove(requestKey)?.error(
                            "notify_failed",
                            "Descriptor write failed with status $status",
                            null,
                        )
                    }
                    // Descriptor write may be part of enabling notifications; clear any write-in-progress flag
                    writeInProgress.remove(requestKey)
                    Log.d(TAG, "Descriptor write completed for $requestKey with status $status")
                }
            }

            override fun onCharacteristicChanged(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
            ) {
                notificationSink?.success(createNotificationEvent(gatt.device.address, characteristic))
                Log.d(TAG, "Notification received from ${gatt.device.address} ${characteristic.uuid}")
            }
        })
    }

    private fun disconnect(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        val deviceId = arguments?.get("deviceId") as? String
        val gatt = deviceId?.let { gattConnections[it] }

        if (gatt == null) {
            result.error("not_connected", "Device is not connected.", null)
            return
        }

        try {
            // Request a graceful disconnect then close the GATT to free resources.
            Log.d(TAG, "Disconnect requested for device $deviceId")
            gatt.disconnect()
            // Use safeCloseGatt to avoid double-close races and ensure map cleanup
            deviceId?.let { safeCloseGatt(it) }
        } catch (e: Exception) {
            Log.w(TAG, "Error while disconnecting $deviceId: ${e.message}")
        } finally {
            deviceId?.let { gattConnections.remove(it) }
        }

        result.success(null)
    }

    private fun discoverServices(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        val deviceId = arguments?.get("deviceId") as? String
        val gatt = deviceId?.let { gattConnections[it] }

        if (gatt == null) {
            result.error("not_connected", "Device is not connected.", null)
            return
        }

        discoverResults[getRequestKey(deviceId, "discoverServices", "")] = result
        if (!gatt.discoverServices()) {
            discoverResults.remove(getRequestKey(deviceId, "discoverServices", ""))
            result.error("discover_failed", "Service discovery failed to start.", null)
        } else {
            Log.d(TAG, "Service discovery started for $deviceId")
        }
    }

    private fun readCharacteristic(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        val deviceId = arguments?.get("deviceId") as? String
        val serviceUuid = arguments?.get("serviceUuid") as? String
        val characteristicUuid = arguments?.get("characteristicUuid") as? String
        val gatt = deviceId?.let { gattConnections[it] }

        if (gatt == null || serviceUuid == null || characteristicUuid == null) {
            result.error("invalid_arguments", "Invalid readCharacteristic arguments.", null)
            return
        }

        val characteristic = gatt.getService(UUID.fromString(serviceUuid))
            ?.getCharacteristic(UUID.fromString(characteristicUuid))

        if (characteristic == null) {
            result.error("not_found", "Characteristic not found.", null)
            return
        }

        readResults[getRequestKey(deviceId, serviceUuid, characteristicUuid)] = result
        if (!gatt.readCharacteristic(characteristic)) {
            readResults.remove(getRequestKey(deviceId, serviceUuid, characteristicUuid))
            result.error("read_failed", "Characteristic read failed to start.", null)
        }
    }

    private fun writeCharacteristic(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        val deviceId = arguments?.get("deviceId") as? String
        val serviceUuid = arguments?.get("serviceUuid") as? String
        val characteristicUuid = arguments?.get("characteristicUuid") as? String
        val value = (arguments?.get("value") as? List<*>)?.filterIsInstance<Int>()
        val withResponse = arguments?.get("withResponse") as? Boolean ?: true
        val gatt = deviceId?.let { gattConnections[it] }

        if (gatt == null || serviceUuid == null || characteristicUuid == null || value == null) {
            result.error("invalid_arguments", "Invalid writeCharacteristic arguments.", null)
            return
        }

        val characteristic = gatt.getService(UUID.fromString(serviceUuid))
            ?.getCharacteristic(UUID.fromString(characteristicUuid))

        if (characteristic == null) {
            result.error("not_found", "Characteristic not found.", null)
            return
        }

        characteristic.value = value.map { it.toByte() }.toByteArray()
        characteristic.writeType = if (withResponse) {
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        } else {
            BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        }

        val requestKey = getRequestKey(deviceId, serviceUuid, characteristicUuid)
        // Prevent concurrent writes to the same characteristic
        if (writeInProgress.putIfAbsent(requestKey, true) != null) {
            result.error("write_in_progress", "A write to this characteristic is already in progress.", null)
            return
        }

        writeResults[requestKey] = result
        if (!gatt.writeCharacteristic(characteristic)) {
            writeInProgress.remove(requestKey)
            writeResults.remove(requestKey)
            result.error("write_failed", "Characteristic write failed to start.", null)
        } else {
            Log.d(TAG, "Write started for $requestKey")
        }
    }

    private fun setNotification(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        val deviceId = arguments?.get("deviceId") as? String
        val serviceUuid = arguments?.get("serviceUuid") as? String
        val characteristicUuid = arguments?.get("characteristicUuid") as? String
        val gatt = deviceId?.let { gattConnections[it] }

        if (gatt == null || serviceUuid == null || characteristicUuid == null) {
            result.error("invalid_arguments", "Invalid setNotification arguments.", null)
            return
        }

        val characteristic = gatt.getService(UUID.fromString(serviceUuid))
            ?.getCharacteristic(UUID.fromString(characteristicUuid))

        if (characteristic == null) {
            result.error("not_found", "Characteristic not found.", null)
            return
        }

        if (!gatt.setCharacteristicNotification(characteristic, true)) {
            result.error("notify_failed", "Failed to enable notifications.", null)
            return
        }

        val descriptor = characteristic.getDescriptor(CLIENT_CHARACTERISTIC_CONFIG_UUID)
        if (descriptor != null) {
            descriptor.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            notifyResults[getRequestKey(deviceId, serviceUuid, characteristicUuid)] = result
            if (!gatt.writeDescriptor(descriptor)) {
                notifyResults.remove(getRequestKey(deviceId, serviceUuid, characteristicUuid))
                result.error("notify_failed", "Descriptor write failed to start.", null)
            }
            return
        }

        result.success(null)
    }

    private fun sendScanResult(
        device: BluetoothDevice,
        rssi: Int,
        scanRecord: ScanRecord?,
    ): Map<String, Any?> {
        val deviceMap = mutableMapOf<String, Any?>()
        deviceMap["id"] = device.address
        deviceMap["name"] = device.name
        deviceMap["rssi"] = rssi
        deviceMap["serviceUuids"] = scanRecord?.serviceUuids?.map { it.uuid.toString() } ?: emptyList<String>()
        deviceMap["manufacturerData"] = buildManufacturerData(scanRecord)

        return mapOf(
            "device" to deviceMap,
            "rssi" to rssi,
        )
    }

    private fun buildManufacturerData(scanRecord: ScanRecord?): Map<String, List<Int>> {
        val manufacturerData = mutableMapOf<String, List<Int>>()
        scanRecord?.manufacturerSpecificData?.let { data ->
            for (i in 0 until data.size()) {
                val id = data.keyAt(i)
                val bytes = data.valueAt(i)
                manufacturerData[id.toString()] = bytes?.toList()?.map { it.toInt() } ?: emptyList()
            }
        }
        return manufacturerData
    }

    private fun sendConnectionState(deviceId: String, state: String) {
        connectionStateSink?.success(mapOf(
            "deviceId" to deviceId,
            "connectionState" to state,
        ))
    }

    private fun createServices(services: List<BluetoothGattService>): List<Map<String, Any?>> {
        return services.map { service ->
            mapOf(
                "uuid" to service.uuid.toString(),
                "characteristics" to service.characteristics.map { characteristic ->
                    mapOf(
                        "uuid" to characteristic.uuid.toString(),
                        "serviceUuid" to service.uuid.toString(),
                        "properties" to characteristic.properties,
                    )
                },
            )
        }
    }

    private fun createNotificationEvent(
        deviceId: String,
        characteristic: BluetoothGattCharacteristic,
    ): Map<String, Any?> {
        val value = characteristic.value?.toList()?.map { it.toInt() } ?: emptyList<Int>()
        return mapOf(
            "deviceId" to deviceId,
            "serviceUuid" to characteristic.service.uuid.toString(),
            "characteristicUuid" to characteristic.uuid.toString(),
            "value" to value,
        )
    }

    private fun getRequestKey(deviceId: String, serviceUuid: String, characteristicUuid: String) =
        "$deviceId|$serviceUuid|$characteristicUuid"

    // Permissions helpers
    private fun getRequiredPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_CONNECT,
                Manifest.permission.BLUETOOTH_ADVERTISE,
                Manifest.permission.ACCESS_FINE_LOCATION
            )
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
    }

    private fun hasPermissions(): Boolean {
        val ctx = context ?: return false
        return getRequiredPermissions().all { perm ->
            ActivityCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun requestPermissions(result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            // No activity available; cannot request, return current status
            result.success(false)
            return
        }

        val perms = getRequiredPermissions()
        val missing = perms.filter { ActivityCompat.checkSelfPermission(act, it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }

        val code = permissionRequestCode.getAndIncrement()
        pendingPermissionResults[code] = result
        ActivityCompat.requestPermissions(act, missing.toTypedArray(), code)
    }

    // ActivityAware callbacks to handle permission requests
    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addRequestPermissionsResultListener(object : PluginRegistry.RequestPermissionsResultListener {
            override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>?, grantResults: IntArray?): Boolean {
                val result = pendingPermissionResults.remove(requestCode)
                if (result != null) {
                    if (grantResults == null) {
                        result.success(false)
                        return true
                    }
                    val granted = grantResults.all { it == PackageManager.PERMISSION_GRANTED }
                    result.success(granted)
                    return true
                }
                return false
            }
        })
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    private fun safeCloseGatt(deviceId: String) {
        try {
            val removed = gattConnections.remove(deviceId)
            if (removed != null) {
                if (closedGatts.putIfAbsent(deviceId, true) == null) {
                    try {
                        removed.close()
                        Log.d(TAG, "Closed GATT for $deviceId")
                    } catch (e: Exception) {
                        Log.w(TAG, "Error closing GATT for $deviceId: ${e.message}")
                    }
                } else {
                    Log.d(TAG, "GATT for $deviceId already closed")
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "safeCloseGatt error for $deviceId: ${e.message}")
        }
    }
}
