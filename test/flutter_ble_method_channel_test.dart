import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ble/flutter_ble_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MethodChannelFlutterBle platform = MethodChannelFlutterBle();
  const MethodChannel channel = MethodChannel('flutter_ble');
  MethodCall? lastMethodCall;

  setUp(() {
    lastMethodCall = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      lastMethodCall = methodCall;
      if (methodCall.method == 'getPlatformVersion') {
        return '42';
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('getPlatformVersion', () async {
    expect(await platform.getPlatformVersion(), '42');
    expect(lastMethodCall?.method, 'getPlatformVersion');
  });

  test('connect invokes platform method', () async {
    await platform.connect('device-id');
    expect(lastMethodCall?.method, 'connect');
    expect(lastMethodCall?.arguments, {'deviceId': 'device-id'});
  });

  test('disconnect invokes platform method', () async {
    await platform.disconnect('device-id');
    expect(lastMethodCall?.method, 'disconnect');
    expect(lastMethodCall?.arguments, {'deviceId': 'device-id'});
  });

  test('stopScan invokes platform method', () async {
    await platform.stopScan();
    expect(lastMethodCall?.method, 'stopScan');
  });

  test('requestPermissions calls platform and returns result', () async {
    // Override handler to simulate permission prompt result
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      if (methodCall.method == 'requestPermissions') return true;
      lastMethodCall = methodCall;
      return null;
    });

    final granted = await platform.requestPermissions();
    expect(granted, isTrue);
  });

  test('scanForDevices triggers startScan and stopScan on cancel', () async {
    // Listen to the scan stream — this should trigger startScan on the platform
    final subscription = platform.scanForDevices().listen((_) {});

    // Allow microtasks to run and the invoke to be dispatched
    await Future<void>.delayed(Duration(milliseconds: 10));
    expect(lastMethodCall?.method, 'startScan');

    await subscription.cancel();
    // stopScan is invoked by the controller.onCancel handler; allow it to dispatch
    await Future<void>.delayed(Duration(milliseconds: 10));
    expect(lastMethodCall?.method, 'stopScan');
  });
}
