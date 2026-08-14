# flutter_ble

A Flutter plugin for BLE scanning, connecting, service discovery, and characteristic interaction.

## Features

- Scan for BLE devices with optional service UUID filtering
- Connect and disconnect from devices
- Discover services and characteristics
- Read and write characteristic values
- Subscribe to characteristic notifications

## Usage

Import the package and access the singleton instance:

```dart
import 'package:flutter_ble/flutter_ble.dart';

final ble = FlutterBle();
```

Scan for devices:

```dart
final scanSubscription = ble.scanForDevices().listen((result) {
  print('Discovered ${result.device.name ?? result.device.id}');
});

// Stop scanning when you no longer need updates.
await ble.stopScan();
```

Connect and monitor state:

```dart
await ble.connect(deviceId);
ble.deviceConnectionState(deviceId).listen((state) {
  print('Connection state: ${state.connectionState}');
});
```

Read and write a characteristic:

```dart
final value = await ble.readCharacteristic(deviceId, serviceUuid, characteristicUuid);
await ble.writeCharacteristic(deviceId, serviceUuid, characteristicUuid, [1, 2, 3]);
```

Subscribe to notifications:

```dart
final notificationSubscription = ble.subscribeToCharacteristic(deviceId, serviceUuid, characteristicUuid).listen((event) {
  print('Notification value: ${event.value}');
});
```

## Platform setup

### Android

Add BLE permissions to your app manifest and handle runtime permission requests for Android 12+.

```xml
<uses-feature android:name="android.hardware.bluetooth_le" android:required="false" />
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
<uses-permission
    android:name="android.permission.BLUETOOTH_SCAN"
    android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
```

### iOS

Add Bluetooth usage descriptions to your app `Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Required to connect to Bluetooth devices.</string>
<key>NSBluetoothPeripheralUsageDescription</key>
<string>Required to connect to Bluetooth devices.</string>
```

## Notes

This plugin provides a cross-platform BLE API. It assumes the host app manages user permissions and Bluetooth availability.

For apps that need a uniform identifier format across platforms, use `FlutterBle().normalizeDeviceId(deviceId)` before storing or comparing IDs. The helper trims whitespace and lowercases the value so Android MAC-style IDs and iOS/macOS UUIDs can be compared consistently.
