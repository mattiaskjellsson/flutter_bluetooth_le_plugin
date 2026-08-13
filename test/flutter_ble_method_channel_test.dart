import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ble/flutter_ble_method_channel.dart';
import 'package:flutter_ble/src/ble_models.dart';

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
      if (methodCall.method == 'getAdapterState') {
        return 'poweredOn';
      }
      if (methodCall.method == 'requestMtu') {
        return 185;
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

  test('checkPermissions calls platform and returns result', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      lastMethodCall = methodCall;
      if (methodCall.method == 'checkPermissions') return false;
      return null;
    });

    final granted = await platform.checkPermissions();
    expect(granted, isFalse);
    expect(lastMethodCall?.method, 'checkPermissions');
  });

  test('requestPermissions returns false when denied or revoked', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      lastMethodCall = methodCall;
      if (methodCall.method == 'requestPermissions') return false;
      return null;
    });

    final granted = await platform.requestPermissions();
    expect(granted, isFalse);
    expect(lastMethodCall?.method, 'requestPermissions');
  });

  test('getAdapterState calls platform and returns result', () async {
    final state = await platform.getAdapterState();
    expect(state, BleAdapterState.poweredOn);
    expect(lastMethodCall?.method, 'getAdapterState');
  });

  test('requestMtu calls platform and returns negotiated value', () async {
    final mtu = await platform.requestMtu('device-id', 200);
    expect(mtu, 185);
    expect(lastMethodCall?.method, 'requestMtu');
    expect(lastMethodCall?.arguments, {'deviceId': 'device-id', 'mtu': 200});
  });

  test('writeCharacteristic serializes operations per device', () async {
    final callOrder = <int>[];
    final firstWriteGate = Completer<void>();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      if (methodCall.method != 'writeCharacteristic') {
        lastMethodCall = methodCall;
        return null;
      }

      final payload = methodCall.arguments! as Map<Object?, Object?>;
      final value = (payload['value'] as List<Object?>).cast<int>();
      callOrder.add(value.first);
      if (value.first == 1) {
        await firstWriteGate.future;
      }
      return null;
    });

    final firstWrite = platform.writeCharacteristic('device-id', 'service', 'char', [1]);
    final secondWrite = platform.writeCharacteristic('device-id', 'service', 'char', [2]);

    await Future<void>.delayed(Duration(milliseconds: 20));
    expect(callOrder, [1]);

    firstWriteGate.complete();
    await firstWrite;
    await secondWrite;
    expect(callOrder, [1, 2]);
  });

  test('writeCharacteristic queue continues after prior error', () async {
    int writeCallCount = 0;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      if (methodCall.method != 'writeCharacteristic') {
        lastMethodCall = methodCall;
        return null;
      }

      writeCallCount += 1;
      if (writeCallCount == 1) {
        throw PlatformException(code: 'write_failed', message: 'First write failed');
      }
      return null;
    });

    await expectLater(
      platform.writeCharacteristic('device-id', 'service', 'char', [1]),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      platform.writeCharacteristic('device-id', 'service', 'char', [2]),
      completes,
    );
    expect(writeCallCount, 2);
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
