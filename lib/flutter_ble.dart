
export 'src/ble_models.dart';
import 'src/ble_models.dart';
import 'src/ble_models.dart' as ble_models;
import 'flutter_ble_platform_interface.dart';

/// A cross-platform BLE API for scanning, connecting, and interacting with devices.
class FlutterBle {
  FlutterBle._();

  static final FlutterBle instance = FlutterBle._();

  factory FlutterBle() => instance;

  Future<String?> getPlatformVersion() {
    return FlutterBlePlatform.instance.getPlatformVersion();
  }

  Stream<ScanResult> scanForDevices({List<String>? serviceUuids}) {
    return FlutterBlePlatform.instance.scanForDevices(serviceUuids: serviceUuids);
  }

  Future<void> stopScan() {
    return FlutterBlePlatform.instance.stopScan();
  }

  Stream<bool> get isScanning {
    return FlutterBlePlatform.instance.isScanning;
  }

  bool get isScanningNow {
    return FlutterBlePlatform.instance.isScanningNow;
  }

  /// Request runtime permissions required for BLE operations (Android).
  Future<bool> requestPermissions() {
    return FlutterBlePlatform.instance.requestPermissions();
  }

  /// Check whether runtime permissions are currently granted (Android).
  Future<bool> checkPermissions() {
    return FlutterBlePlatform.instance.checkPermissions();
  }

  /// Returns the current Bluetooth adapter state on the active platform.
  Future<BleAdapterState> getAdapterState() {
    return FlutterBlePlatform.instance.getAdapterState();
  }

  Future<void> setLogLevel(LogLevel level, {bool color = true}) {
    return FlutterBlePlatform.instance.setLogLevel(level, color: color);
  }

  LogLevel get logLevel {
    return FlutterBlePlatform.instance.logLevel;
  }

  Future<bool> get isSupported {
    return FlutterBlePlatform.instance.isSupported;
  }

  Future<String> get adapterName {
    return FlutterBlePlatform.instance.adapterName;
  }

  Future<void> turnOn({int timeout = 60}) {
    return FlutterBlePlatform.instance.turnOn(timeout: timeout);
  }

  Future<PhySupport> getPhySupport() {
    return FlutterBlePlatform.instance.getPhySupport();
  }

  Future<List<BleDevice>> get connectedDevices {
    return FlutterBlePlatform.instance.connectedDevices;
  }

  Future<List<BleDevice>> get systemDevices {
    return FlutterBlePlatform.instance.systemDevices;
  }

  Future<List<BleDevice>> get bondedDevices {
    return FlutterBlePlatform.instance.bondedDevices;
  }

  /// Requests an MTU for an active connection and returns the negotiated value.
  Future<int> requestMtu(String deviceId, int mtu) {
    return FlutterBlePlatform.instance.requestMtu(deviceId, mtu);
  }

  Future<void> connect(String deviceId) {
    return FlutterBlePlatform.instance.connect(deviceId);
  }

  Future<void> disconnect(String deviceId) {
    return FlutterBlePlatform.instance.disconnect(deviceId);
  }

  Stream<ConnectionStateUpdate> connectionStateStream() {
   return FlutterBlePlatform.instance.connectionStateStream();
  }

  Stream<ConnectionStateUpdate> deviceConnectionState(String deviceId) {
   return FlutterBlePlatform.instance.deviceConnectionState(deviceId);
  }

  String normalizeDeviceId(String deviceId) {
   return ble_models.normalizeDeviceId(deviceId);
  }

  Future<List<BleService>> discoverServices(String deviceId) {
    return FlutterBlePlatform.instance.discoverServices(deviceId);
  }

  Future<List<int>> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) {
    return FlutterBlePlatform.instance.readCharacteristic(
      deviceId,
      serviceUuid,
      characteristicUuid,
    );
  }

  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    bool withResponse = true,
  }) {
    return FlutterBlePlatform.instance.writeCharacteristic(
      deviceId,
      serviceUuid,
      characteristicUuid,
      value,
      withResponse: withResponse,
    );
  }

  Stream<CharacteristicValue> subscribeToCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) {
    return FlutterBlePlatform.instance.subscribeToCharacteristic(
      deviceId,
      serviceUuid,
      characteristicUuid,
    );
  }
}
