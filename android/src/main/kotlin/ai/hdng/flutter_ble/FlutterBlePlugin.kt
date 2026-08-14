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
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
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

    private var hasScanListeners = false
    private var hasConnectionStateListeners = false
    private var hasNotificationListeners = false

    private var context: Context? = null
    private var activity: Activity? = null
    private var bluetoothAdapter: BluetoothAdapter? = null
    private var bluetoothLeScanner: android.bluetooth.le.BluetoothLeScanner? = null
    private var scanCallback: ScanCallback? = null

    // Permission request handling
    private val permissionRequestCode = java.util.concurrent.atomic.AtomicInteger(1000)
    private val pendingPermissionResults = ConcurrentHashMap<Int, MethodChannel.Result>()
    private val turnOnRequestCode = java.util.concurrent.atomic.AtomicInteger(2000)
    private val pendingTurnOnResults = ConcurrentHashMap<Int, MethodChannel.Result>()

    // Use concurrent maps to avoid races between GATT callbacks and method channel threads.
    private val gattConnections = ConcurrentHashMap<String, BluetoothGatt>()
    private val connectResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val discoverResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val readResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val writeResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val notifyResults = ConcurrentHashMap<String, MethodChannel.Result>()
    private val mtuResults = ConcurrentHashMap<String, MethodChannel.Result>()

    // Track write-in-progress per request key to prevent concurrent writes to same characteristic
    private val writeInProgress = ConcurrentHashMap<String, Boolean>()

    // Track closed GATTs to avoid double-closing
    private val closedGatts = ConcurrentHashMap<String, Boolean>()
    private var bluetoothStateReceiver: BroadcastReceiver? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        val bluetoothManager =
            context?.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        bluetoothAdapter = bluetoothManager?.adapter
        bluetoothLeScanner = bluetoothAdapter?.bluetoothLeScanner

        channel = MethodChannel(binding.binaryMessenger, "flutter_ble")
        channel.setMethodCallHandler(this)

        bluetoothStateReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
                val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
                if (state == BluetoothAdapter.STATE_OFF || state == BluetoothAdapter.STATE_TURNING_OFF) {
                    cleanupActiveConnections("adapter_state_change")
                }
            }
        }
        context?.registerReceiver(bluetoothStateReceiver, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED))

        scanEventChannel = EventChannel(binding.binaryMessenger, "flutter_ble/scan")
        scanEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                scanSink = events
                hasScanListeners = true
            }
 
            override fun onCancel(arguments: Any?) {
                scanSink = null
                hasScanListeners = false
                if (!hasScanListeners) {
                    stopScan()
                }
            }
        })

        connectionStateEventChannel =
            EventChannel(binding.binaryMessenger, "flutter_ble/connection_state")
        connectionStateEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                connectionStateSink = events
                hasConnectionStateListeners = true
            }
 
            override fun onCancel(arguments: Any?) {
                connectionStateSink = null
                hasConnectionStateListeners = false
            }
        })

        notificationEventChannel =
            EventChannel(binding.binaryMessenger, "flutter_ble/notifications")
        notificationEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                notificationSink = events
                hasNotificationListeners = true
            }
 
            override fun onCancel(arguments: Any?) {
                notificationSink = null
                hasNotificationListeners = false
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        try {
            bluetoothStateReceiver?.let { receiver ->
                context?.unregisterReceiver(receiver)
            }
        } catch (_: IllegalArgumentException) {
            // Receiver was not registered.
        }

        cleanupActiveConnections("engine_detached")
        context = null
        activity = null
        bluetoothAdapter = null
        bluetoothLeScanner = null
        bluetoothStateReceiver = null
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
                if (!ensurePermissions(result)) {
                    return
                }
                startScan(call.arguments as? Map<String, Any?>, result)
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
            "getAdapterState" -> {
                result.success(getAdapterState())
            }
            "adapterName" -> {
                result.success(bluetoothAdapter?.name ?: "")
            }
            "setLogLevel" -> {
                result.success(null)
            }
            "turnOn" -> {
                turnOn(result)
            }
            "getPhySupport" -> {
                result.success(
                    mapOf(
                        "le2M" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O),
                        "leCoded" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O),
                    )
                )
            }
            "connectedDevices" -> {
                result.success(serializeDevices(gattConnections.values.map { it.device }))
            }
            "systemDevices" -> {
                result.success(serializeDevices(bluetoothAdapter?.bondedDevices?.toList().orEmpty()))
            }
            "bondedDevices" -> {
                result.success(serializeDevices(bluetoothAdapter?.bondedDevices?.toList().orEmpty()))
            }
            "requestMtu" -> {
                requestMtu(call.arguments as? Map<String, Any?>, result)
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

        val serviceUuids = (arguments?.get("serviceUuids") as? List<*>)
            ?.filterIsInstance<String>()
            ?.mapNotNull { uuidString ->
                try {
                    UUID.fromString(uuidString)
                } catch (exception: IllegalArgumentException) {
                    null
                }
            }

        Log.d(TAG, "Starting BLE scan with serviceUuids=$serviceUuids")
        val filters = serviceUuids?.map { serviceUuid ->
            ScanFilter.Builder()
                .setServiceUuid(android.os.ParcelUuid(serviceUuid))
                .build()
        } ?: emptyList()

        scanCallback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val scanRecord = result.scanRecord
                runOnMain {
                    scanSink?.success(sendScanResult(result.device, result.rssi, scanRecord))
                }
            }

            override fun onScanFailed(errorCode: Int) {
                runOnMain {
                    scanSink?.error(
                        "scan_failed",
                        "Scan failed with error code $errorCode",
                        null,
                    )
                }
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
        if (!verifyBluetoothAvailable(result)) return
        if (!ensurePermissions(result)) return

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
                        replySuccess(connectResults.remove(id), null)
                    }
                    BluetoothGatt.STATE_DISCONNECTED -> {
                        // Report disconnected, resolve any pending connect result as an error,
                        // and clean up the GATT connection to avoid resource leaks.
                        sendConnectionState(id, "disconnected")
                        replyError(
                            connectResults.remove(id),
                            "connection_failed",
                            "Disconnected while attempting connection.",
                        )

                        // Close and remove connection if still present
                        safeCloseGatt(id)

                        // Clean up any pending request results for this device
                        Log.d(TAG, "Device $id disconnected; cleaned up pending requests")
                        failPendingResultsForDevice(
                            deviceId = id,
                            code = "connection_lost",
                            message = "Peripheral connection was lost.",
                        )
                    }
                }
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
                val requestKey = getRequestKey(gatt.device.address, "discoverServices", "")
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    replySuccess(discoverResults.remove(requestKey), createServices(gatt.services))
                } else {
                    replyError(
                        discoverResults.remove(requestKey),
                        "discover_failed",
                        "Service discovery failed with status $status",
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
                    replySuccess(readResults.remove(requestKey), characteristic.value?.toList() ?: emptyList<Int>())
                } else {
                    replyError(
                        readResults.remove(requestKey),
                        "read_failed",
                        "Characteristic read failed with status $status",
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
                    replySuccess(writeResults.remove(requestKey), null)
                } else {
                    replyError(
                        writeResults.remove(requestKey),
                        "write_failed",
                        "Characteristic write failed with status $status",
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
                        replySuccess(notifyResults.remove(requestKey), null)
                    } else {
                        replyError(
                            notifyResults.remove(requestKey),
                            "notify_failed",
                            "Descriptor write failed with status $status",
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
                runOnMain {
                    notificationSink?.success(createNotificationEvent(gatt.device.address, characteristic))
                }
                Log.d(TAG, "Notification received from ${gatt.device.address} ${characteristic.uuid}")
            }

            override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
                val deviceId = gatt.device.address
                val pending = mtuResults.remove(deviceId) ?: return
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    replySuccess(pending, mtu)
                } else {
                    replyError(pending, "mtu_failed", "MTU request failed with status $status")
                }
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
        if (!verifyBluetoothAvailable(result)) return
        if (!ensurePermissions(result)) return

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
        if (!verifyBluetoothAvailable(result)) return
        if (!ensurePermissions(result)) return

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
        if (!verifyBluetoothAvailable(result)) return
        if (!ensurePermissions(result)) return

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
        if (!verifyBluetoothAvailable(result)) return
        if (!ensurePermissions(result)) return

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

    private fun requestMtu(arguments: Map<String, Any?>?, result: MethodChannel.Result) {
        if (!verifyBluetoothAvailable(result)) return
        if (!ensurePermissions(result)) return

        val deviceId = arguments?.get("deviceId") as? String
        val requestedMtu = arguments?.get("mtu") as? Int
        val gatt = deviceId?.let { gattConnections[it] }
        if (gatt == null || requestedMtu == null) {
            result.error("invalid_arguments", "Invalid requestMtu arguments.", null)
            return
        }
        if (requestedMtu < 23) {
            result.error("invalid_mtu", "Requested MTU must be >= 23.", null)
            return
        }

        mtuResults[deviceId] = result
        if (!gatt.requestMtu(requestedMtu)) {
            mtuResults.remove(deviceId)
            result.error("mtu_failed", "MTU request failed to start.", null)
        }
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
        runOnMain {
            connectionStateSink?.success(mapOf(
                "deviceId" to deviceId,
                "connectionState" to state,
            ))
        }
    }

    private fun failPendingResultsForDevice(deviceId: String, code: String, message: String) {
        replyError(discoverResults.remove(getRequestKey(deviceId, "discoverServices", "")), code, message)
        replyError(mtuResults.remove(deviceId), code, message)

        val prefix = "$deviceId|"
        val readKeys = readResults.keys.filter { it.startsWith(prefix) }.toList()
        for (key in readKeys) {
            replyError(readResults.remove(key), code, message)
        }

        val writeKeys = writeResults.keys.filter { it.startsWith(prefix) }.toList()
        for (key in writeKeys) {
            replyError(writeResults.remove(key), code, message)
        }

        val notifyKeys = notifyResults.keys.filter { it.startsWith(prefix) }.toList()
        for (key in notifyKeys) {
            replyError(notifyResults.remove(key), code, message)
        }

        val inProgressKeys = writeInProgress.keys.filter { it.startsWith(prefix) }.toList()
        for (key in inProgressKeys) {
            writeInProgress.remove(key)
        }
    }

    private fun runOnMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
            return
        }
        mainHandler.post(action)
    }

    private fun replySuccess(result: MethodChannel.Result?, value: Any?) {
        if (result == null) return
        runOnMain {
            result.success(value)
        }
    }

    private fun replyError(result: MethodChannel.Result?, code: String, message: String) {
        if (result == null) return
        runOnMain {
            result.error(code, message, null)
        }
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
    private fun ensurePermissions(result: MethodChannel.Result): Boolean {
        if (!hasPermissions()) {
            val missing = getRequiredPermissions().filter {
                ActivityCompat.checkSelfPermission(context ?: activity ?: return false, it) != PackageManager.PERMISSION_GRANTED
            }
            result.error(
                "permission_required",
                "Required Bluetooth permissions are not granted. Missing: ${missing.joinToString()}",
                null,
            )
            return false
        }
        return true
    }

    private fun verifyBluetoothAvailable(result: MethodChannel.Result): Boolean {
        if (bluetoothAdapter == null) {
            result.error("bluetooth_not_available", "Bluetooth adapter is unavailable.", null)
            return false
        }

        if (bluetoothAdapter?.isEnabled != true) {
            result.error("bluetooth_off", "Bluetooth adapter is turned off.", null)
            return false
        }

        return true
    }

    private fun getAdapterState(): String {
        val adapter = bluetoothAdapter ?: return "unsupported"
        return when (adapter.state) {
            BluetoothAdapter.STATE_ON -> "poweredOn"
            BluetoothAdapter.STATE_OFF -> "poweredOff"
            BluetoothAdapter.STATE_TURNING_ON,
            BluetoothAdapter.STATE_TURNING_OFF -> "resetting"
            else -> "unknown"
        }
    }

    private fun turnOn(result: MethodChannel.Result) {
        val adapter = bluetoothAdapter
        if (adapter == null) {
            result.success(false)
            return
        }
        if (adapter.isEnabled) {
            result.success(true)
            return
        }

        val act = activity
        if (act == null) {
            result.success(false)
            return
        }

        val requestCode = turnOnRequestCode.getAndIncrement()
        pendingTurnOnResults[requestCode] = result
        val intent = Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)
        act.startActivityForResult(intent, requestCode)
    }

    private fun serializeDevices(devices: Collection<BluetoothDevice>): List<Map<String, Any?>> {
        return devices.map { device ->
            mapOf(
                "id" to device.address,
                "name" to device.name,
                "rssi" to null,
                "serviceUuids" to emptyList<String>(),
                "manufacturerData" to emptyMap<String, List<Int>>(),
            )
        }
    }

    private fun getRequiredPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_CONNECT,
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
            // No activity available; cannot request, return current status.
            result.success(false)
            return
        }

        val perms = getRequiredPermissions()
        val missing = perms.filter {
            ActivityCompat.checkSelfPermission(act, it) != PackageManager.PERMISSION_GRANTED
        }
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
            override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
                val result = pendingPermissionResults.remove(requestCode)
                if (result != null) {
                    val granted = grantResults.all { it == PackageManager.PERMISSION_GRANTED }
                    result.success(granted)
                    return true
                }
                return false
            }
        })
        binding.addActivityResultListener(object : PluginRegistry.ActivityResultListener {
            override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
                val result = pendingTurnOnResults.remove(requestCode)
                if (result != null) {
                    result.success(resultCode == Activity.RESULT_OK || bluetoothAdapter?.isEnabled == true)
                    return true
                }
                return false
            }
        })
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
        stopScan()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
        cleanupActiveConnections("activity_detached")
    }

    private fun cleanupActiveConnections(reason: String) {
        Log.d(TAG, "Cleaning up BLE state: $reason")
        stopScan()
        val connectedDeviceIds = gattConnections.keys.toList()
        connectedDeviceIds.forEach { safeCloseGatt(it) }
        gattConnections.clear()
        closedGatts.clear()

        pendingPermissionResults.values.forEach { it.success(false) }
        pendingPermissionResults.clear()
        pendingTurnOnResults.values.forEach { it.success(false) }
        pendingTurnOnResults.clear()

        connectResults.values.forEach { replyError(it, "lifecycle_cleanup", "Bluetooth session was interrupted.") }
        connectResults.clear()
        connectedDeviceIds.forEach {
            failPendingResultsForDevice(
                deviceId = it,
                code = "lifecycle_cleanup",
                message = "Bluetooth session was interrupted.",
            )
        }
        discoverResults.values.forEach { replyError(it, "lifecycle_cleanup", "Bluetooth session was interrupted.") }
        discoverResults.clear()
        readResults.values.forEach { replyError(it, "lifecycle_cleanup", "Bluetooth session was interrupted.") }
        readResults.clear()
        writeResults.values.forEach { replyError(it, "lifecycle_cleanup", "Bluetooth session was interrupted.") }
        writeResults.clear()
        notifyResults.values.forEach { replyError(it, "lifecycle_cleanup", "Bluetooth session was interrupted.") }
        notifyResults.clear()
        mtuResults.values.forEach { replyError(it, "lifecycle_cleanup", "Bluetooth session was interrupted.") }
        mtuResults.clear()
        writeInProgress.clear()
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
