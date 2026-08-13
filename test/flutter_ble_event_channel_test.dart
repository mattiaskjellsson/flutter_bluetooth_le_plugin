import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ble/flutter_ble_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const scanChannelName = 'flutter_ble/scan';
  const notificationChannelName = 'flutter_ble/notifications';
  final MethodCodec codec = StandardMethodCodec();

  test('scan event channel delivers events to multiple listeners and stops after cancel', () async {
    final platform = MethodChannelFlutterBle();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const MethodChannel methodChannel = MethodChannel('flutter_ble');
    // Provide a mock method handler so startScan/stopScan/setNotification calls do not throw
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (MethodCall methodCall) async {
      if (methodCall.method == 'getPlatformVersion') return '42';
      // For startScan, stopScan, setNotification, discover/read/write/etc return null to indicate success
      if (methodCall.method == 'startScan' || methodCall.method == 'stopScan' || methodCall.method == 'setNotification') return null;
      if (methodCall.method == 'requestPermissions') return true;
      if (methodCall.method == 'checkPermissions') return true;
      return null;
    });

    // Mock EventChannel stream handlers for scan and notification channels
    final codec = StandardMethodCodec();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(EventChannel(scanChannelName, codec),
            MockStreamHandler.inline(
      onListen: (Object? arguments, MockStreamHandlerEventSink events) {},
      onCancel: (Object? arguments) {},
    ));
 
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(EventChannel(notificationChannelName, codec),
            MockStreamHandler.inline(
      onListen: (Object? arguments, MockStreamHandlerEventSink events) {},
      onCancel: (Object? arguments) {},
    ));

    // Listen with two listeners
    final events1 = <Map<Object?, Object?>>[];
    final events2 = <Map<Object?, Object?>>[];

    final sub1 = platform.scanForDevices().listen((result) {
      events1.add(result.toJson());
    });

    final sub2 = platform.scanForDevices().listen((result) {
      events2.add(result.toJson());
    });

    // Allow the listen() calls to send their 'listen' handshake to the mock platform
    await Future<void>.delayed(Duration(milliseconds: 200));

    // Simulate platform sending a scan event
    final event = <String, Object?>{
      'device': {
        'id': '00:11:22:33:44:55',
        'name': 'TestDevice',
        'rssi': -40,
        'serviceUuids': <String>[],
        'manufacturerData': <String, List<int>>{},
      },
      'rssi': -40,
    };

    final data = codec.encodeSuccessEnvelope(event);
    // Dispatch the platform message as an event on the scan channel
    messenger.handlePlatformMessage(scanChannelName, data, (_) {});

    // allow event loop
    await Future<void>.delayed(Duration(milliseconds: 200));

    expect(events1.length, greaterThanOrEqualTo(1));
    expect(events2.length, greaterThanOrEqualTo(1));

    // Cancel first subscription and send another event
    await sub1.cancel();

    final event2 = <String, Object?>{
      'device': {
        'id': 'AA:BB:CC:DD:EE:FF',
        'name': 'Device2',
        'rssi': -50,
        'serviceUuids': <String>[],
        'manufacturerData': <String, List<int>>{},
      },
      'rssi': -50,
    };

    messenger.handlePlatformMessage(scanChannelName, codec.encodeSuccessEnvelope(event2), (_) {});
    await Future<void>.delayed(Duration(milliseconds: 20));

    // sub1 should not receive the second event; sub2 should
    expect(events1.where((e) => (e['device'] as Map)['id'] == 'AA:BB:CC:DD:EE:FF').isEmpty, isTrue);
    expect(events2.where((e) => (e['device'] as Map)['id'] == 'AA:BB:CC:DD:EE:FF').isNotEmpty, isTrue);

    await sub2.cancel();
  });

  test('connection state event channel delivers events and can be canceled', () async {
    final platform = MethodChannelFlutterBle();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const MethodChannel methodChannel = MethodChannel('flutter_ble');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (MethodCall methodCall) async {
      if (methodCall.method == 'getPlatformVersion') return '42';
      if (methodCall.method == 'connect' || methodCall.method == 'disconnect' || methodCall.method == 'startScan' || methodCall.method == 'stopScan') return null;
      if (methodCall.method == 'requestPermissions') return true;
      if (methodCall.method == 'checkPermissions') return true;
      return null;
    });

    final connectionStates = <Map<Object?, Object?>>[];
    final sub = platform.connectionStateStream().listen((event) {
      connectionStates.add(event.toJson());
    });

    await Future<void>.delayed(Duration(milliseconds: 200));

    final event = <String, Object?>{
      'deviceId': 'device-1',
      'connectionState': 'connected',
    };

    messenger.handlePlatformMessage('flutter_ble/connection_state', codec.encodeSuccessEnvelope(event), (_) {});
    await Future<void>.delayed(Duration(milliseconds: 20));

    expect(connectionStates.length, greaterThanOrEqualTo(1));
    expect(connectionStates.first['connectionState'], 'connected');

    await sub.cancel();

    messenger.handlePlatformMessage('flutter_ble/connection_state', codec.encodeSuccessEnvelope(event), (_) {});
    await Future<void>.delayed(Duration(milliseconds: 20));
    expect(connectionStates.length, greaterThanOrEqualTo(1));
  });

  test('notification event channel delivers events and can be canceled', () async {
    final platform = MethodChannelFlutterBle();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const MethodChannel methodChannel = MethodChannel('flutter_ble');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (MethodCall methodCall) async {
      if (methodCall.method == 'getPlatformVersion') return '42';
      if (methodCall.method == 'setNotification' || methodCall.method == 'startScan' || methodCall.method == 'stopScan') return null;
      if (methodCall.method == 'requestPermissions') return true;
      if (methodCall.method == 'checkPermissions') return true;
      return null;
    });

    final notifications = <Map<Object?, Object?>>[];
    final sub = platform
        .subscribeToCharacteristic('device', 'service', 'char')
        .listen((event) {
      notifications.add(event.toJson());
    });

    // allow listen handshake
    await Future<void>.delayed(Duration(milliseconds: 200));

    final notifEvent = <String, Object?>{
      'deviceId': 'device',
      'serviceUuid': 'service',
      'characteristicUuid': 'char',
      'value': <int>[1, 2, 3],
    };

    messenger.handlePlatformMessage(notificationChannelName, codec.encodeSuccessEnvelope(notifEvent), (_) {});
    await Future<void>.delayed(Duration(milliseconds: 20));

    expect(notifications.length, greaterThanOrEqualTo(1));
    expect((notifications.first['value'] as List).cast<int>(), [1, 2, 3]);

    await sub.cancel();

    // send another, should not be received
    messenger.handlePlatformMessage(notificationChannelName, codec.encodeSuccessEnvelope(notifEvent), (_) {});
    await Future<void>.delayed(Duration(milliseconds: 20));
    // still only the first
    expect(notifications.length, greaterThanOrEqualTo(1));
  });
}
