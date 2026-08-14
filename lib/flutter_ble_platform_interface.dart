import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'flutter_ble_method_channel.dart';
import 'src/ble_models.dart';

abstract class FlutterBlePlatform extends PlatformInterface {
  /// Constructs a FlutterBlePlatform.
  FlutterBlePlatform() : super(token: _token);

  static final Object _token = Object();

  static FlutterBlePlatform _instance = MethodChannelFlutterBle();

  /// The default instance of [FlutterBlePlatform] to use.
  ///
  /// Defaults to [MethodChannelFlutterBle].
  static FlutterBlePlatform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [FlutterBlePlatform] when
  /// they register themselves.
  static set instance(FlutterBlePlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> getPlatformVersion() {
    throw UnimplementedError('platformVersion() has not been implemented.');
  }

  Stream<ScanResult> scanForDevices({List<String>? serviceUuids}) {
    throw UnimplementedError('scanForDevices() has not been implemented.');
  }

  Future<void> stopScan() {
    throw UnimplementedError('stopScan() has not been implemented.');
  }

  Stream<bool> get isScanning {
    throw UnimplementedError('isScanning has not been implemented.');
  }

  bool get isScanningNow {
    throw UnimplementedError('isScanningNow has not been implemented.');
  }

  /// Request the runtime permissions required for BLE operations. Returns true if granted.
  Future<bool> requestPermissions() {
    throw UnimplementedError('requestPermissions() has not been implemented.');
  }

  /// Returns whether the required runtime permissions are currently granted.
  Future<bool> checkPermissions() {
    throw UnimplementedError('checkPermissions() has not been implemented.');
  }

  Future<BleAdapterState> getAdapterState() {
    throw UnimplementedError('getAdapterState() has not been implemented.');
  }

  Future<void> setLogLevel(LogLevel level, {bool color = true}) {
    throw UnimplementedError('setLogLevel() has not been implemented.');
  }

  LogLevel get logLevel {
    throw UnimplementedError('logLevel has not been implemented.');
  }

  Future<bool> get isSupported {
    throw UnimplementedError('isSupported has not been implemented.');
  }

  Future<String> get adapterName {
    throw UnimplementedError('adapterName has not been implemented.');
  }

  Future<void> turnOn({int timeout = 60}) {
    throw UnimplementedError('turnOn() has not been implemented.');
  }

  Future<PhySupport> getPhySupport() {
    throw UnimplementedError('getPhySupport() has not been implemented.');
  }

  Future<List<BleDevice>> get connectedDevices {
    throw UnimplementedError('connectedDevices has not been implemented.');
  }

  Future<List<BleDevice>> get systemDevices {
    throw UnimplementedError('systemDevices has not been implemented.');
  }

  Future<List<BleDevice>> get bondedDevices {
    throw UnimplementedError('bondedDevices has not been implemented.');
  }

  Future<int> requestMtu(String deviceId, int mtu) {
    throw UnimplementedError('requestMtu() has not been implemented.');
  }

  Future<void> connect(String deviceId) {
    throw UnimplementedError('connect() has not been implemented.');
  }

  Future<void> disconnect(String deviceId) {
    throw UnimplementedError('disconnect() has not been implemented.');
  }

  Stream<ConnectionStateUpdate> connectionStateStream() {
    throw UnimplementedError('connectionStateStream() has not been implemented.');
  }

  Stream<ConnectionStateUpdate> deviceConnectionState(String deviceId) {
    throw UnimplementedError('deviceConnectionState() has not been implemented.');
  }

  Future<List<BleService>> discoverServices(String deviceId) {
    throw UnimplementedError('discoverServices() has not been implemented.');
  }

  Future<List<int>> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) {
    throw UnimplementedError('readCharacteristic() has not been implemented.');
  }

  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    bool withResponse = true,
  }) {
    throw UnimplementedError('writeCharacteristic() has not been implemented.');
  }

  Stream<CharacteristicValue> subscribeToCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) {
    throw UnimplementedError('subscribeToCharacteristic() has not been implemented.');
  }
}
