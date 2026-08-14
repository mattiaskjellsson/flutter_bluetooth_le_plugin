import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ble/flutter_ble.dart';
import 'package:flutter_ble/flutter_ble_platform_interface.dart';
import 'package:flutter_ble/flutter_ble_method_channel.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockFlutterBlePlatform
    with MockPlatformInterfaceMixin
    implements FlutterBlePlatform {
  @override
  Future<String?> getPlatformVersion() => Future.value('42');

  @override
  Stream<ScanResult> scanForDevices({List<String>? serviceUuids}) {
    return Stream.value(ScanResult(
      device: BleDevice(id: 'id', name: 'device'),
      rssi: -50,
    ));
  }

  @override
  Future<void> stopScan() => Future.value();

  @override
  Stream<bool> get isScanning => Stream.value(false);

  @override
  bool get isScanningNow => false;

  @override
  Future<void> setLogLevel(LogLevel level, {bool color = true}) => Future.value();

  @override
  LogLevel get logLevel => LogLevel.none;

  @override
  Future<bool> get isSupported => Future.value(true);

  @override
  Future<String> get adapterName => Future.value('test-adapter');

  @override
  Future<void> turnOn({int timeout = 60}) => Future.value();

  @override
  Future<PhySupport> getPhySupport() => Future.value(PhySupport(le2M: true, leCoded: true));

  @override
  Future<List<BleDevice>> get connectedDevices => Future.value(<BleDevice>[]);

  @override
  Future<List<BleDevice>> get systemDevices => Future.value(<BleDevice>[]);

  @override
  Future<List<BleDevice>> get bondedDevices => Future.value(<BleDevice>[]);

  @override
  Future<void> connect(String deviceId) => Future.value();

  @override
  Future<void> disconnect(String deviceId) => Future.value();

  @override
  Future<bool> requestPermissions() => Future.value(true);

  @override
  Future<bool> checkPermissions() => Future.value(true);

  @override
  Future<BleAdapterState> getAdapterState() => Future.value(BleAdapterState.poweredOn);

  @override
  Future<int> requestMtu(String deviceId, int mtu) => Future.value(mtu);

  @override
  Stream<ConnectionStateUpdate> connectionStateStream() {
    return Stream.value(ConnectionStateUpdate(
      deviceId: 'device',
      connectionState: BleConnectionState.connected,
    ));
  }

  @override
  Stream<ConnectionStateUpdate> deviceConnectionState(String deviceId) {
    return Stream.value(ConnectionStateUpdate(
      deviceId: deviceId,
      connectionState: BleConnectionState.connected,
    ));
  }

  @override
  Future<List<BleService>> discoverServices(String deviceId) {
    return Future.value(<BleService>[]);
  }

  @override
  Future<List<int>> readCharacteristic(
          String deviceId, String serviceUuid, String characteristicUuid) =>
      Future.value(<int>[]);

  @override
  Future<void> writeCharacteristic(
          String deviceId,
          String serviceUuid,
          String characteristicUuid,
          List<int> value,
          {bool withResponse = true}) =>
      Future.value();

  @override
  Stream<CharacteristicValue> subscribeToCharacteristic(
          String deviceId, String serviceUuid, String characteristicUuid) =>
      Stream.value(CharacteristicValue(
        deviceId: deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
        value: <int>[1, 2, 3],
      ));
}

void main() {
  late FlutterBlePlatform initialPlatform;

  setUp(() {
    initialPlatform = FlutterBlePlatform.instance;
  });

  tearDown(() {
    FlutterBlePlatform.instance = initialPlatform;
  });

  test('$MethodChannelFlutterBle is the default instance', () {
    expect(initialPlatform, isA<MethodChannelFlutterBle>());
  });

  test('getPlatformVersion', () async {
    FlutterBle flutterBlePlugin = FlutterBle();
    MockFlutterBlePlatform fakePlatform = MockFlutterBlePlatform();
    FlutterBlePlatform.instance = fakePlatform;

    expect(await flutterBlePlugin.getPlatformVersion(), '42');
  });

  test('singleton returns the same instance', () {
    final first = FlutterBle();
    final second = FlutterBle();

    expect(identical(first, second), isTrue);
  });

  test('scanForDevices returns scan results', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    final results = await FlutterBle().scanForDevices().first;

    expect(results.device.id, 'id');
    expect(results.rssi, -50);
  });

  test('stopScan completes successfully', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    await expectLater(FlutterBle().stopScan(), completes);
  });

  test('connect and disconnect complete successfully', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    await expectLater(FlutterBle().connect('device'), completes);
    await expectLater(FlutterBle().disconnect('device'), completes);
  });

  test('requestMtu returns requested value', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    final mtu = await FlutterBle().requestMtu('device', 128);
    expect(mtu, 128);
  });

  test('normalizeDeviceId lowercases and trims input', () {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    expect(FlutterBle().normalizeDeviceId('  ABC-123  '), 'abc-123');
  });

  test('discoverServices returns an empty list', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    final services = await FlutterBle().discoverServices('device');

    expect(services, isEmpty);
  });

  test('readCharacteristic returns a value list', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    final value = await FlutterBle().readCharacteristic('device', 'service', 'char');

    expect(value, isEmpty);
  });

  test('writeCharacteristic completes successfully', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    await expectLater(
      FlutterBle().writeCharacteristic('device', 'service', 'char', [1, 2, 3]),
      completes,
    );
  });

  test('subscribeToCharacteristic returns characteristic updates', () async {
    FlutterBlePlatform.instance = MockFlutterBlePlatform();
    final notification = await FlutterBle()
        .subscribeToCharacteristic('device', 'service', 'char')
        .first;

    expect(notification.deviceId, 'device');
    expect(notification.serviceUuid, 'service');
    expect(notification.characteristicUuid, 'char');
    expect(notification.value, [1, 2, 3]);
  });
}
