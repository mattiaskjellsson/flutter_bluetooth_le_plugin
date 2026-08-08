import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'flutter_ble_platform_interface.dart';
import 'src/ble_models.dart';

/// An implementation of [FlutterBlePlatform] that uses method channels.
class MethodChannelFlutterBle extends FlutterBlePlatform {
  static const MethodChannel _methodChannel = MethodChannel('flutter_ble');
  static const EventChannel _scanEventChannel = EventChannel('flutter_ble/scan');
  static const EventChannel _connectionStateEventChannel =
      EventChannel('flutter_ble/connection_state');
  static const EventChannel _notificationEventChannel =
      EventChannel('flutter_ble/notifications');

  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final MethodChannel methodChannel = _methodChannel;

  @visibleForTesting
  final EventChannel scanEventChannel = _scanEventChannel;

  @visibleForTesting
  final EventChannel connectionStateEventChannel =
      _connectionStateEventChannel;

  @visibleForTesting
  final EventChannel notificationEventChannel = _notificationEventChannel;

  @override
  Future<String?> getPlatformVersion() async {
    return methodChannel.invokeMethod<String>('getPlatformVersion');
  }

  @override
  Stream<ScanResult> scanForDevices({List<String>? serviceUuids}) {
    return Stream.multi((controller) {
      final arguments = <String, Object?>{
        'serviceUuids': serviceUuids,
      };

      final subscription = scanEventChannel
          .receiveBroadcastStream(arguments)
          .listen(
        (event) {
          controller.add(ScanResult.fromJson(
            Map<Object?, Object?>.from(event as Map<Object?, Object?>),
          ));
        },
        onError: controller.addError,
        onDone: controller.close,
      );

      methodChannel.invokeMethod<void>('startScan', arguments).catchError(controller.addError);

      controller.onCancel = () async {
        await subscription.cancel();
        await methodChannel.invokeMethod<void>('stopScan');
      };
    });
  }

  @override
  Future<void> stopScan() async {
    await methodChannel.invokeMethod<void>('stopScan');
  }

  @override
  Future<bool> requestPermissions() async {
    final granted = await methodChannel.invokeMethod<bool>('requestPermissions');
    return granted ?? false;
  }

  @override
  Future<bool> checkPermissions() async {
    final granted = await methodChannel.invokeMethod<bool>('checkPermissions');
    return granted ?? false;
  }

  @override
  Future<void> connect(String deviceId) async {
    await methodChannel.invokeMethod<void>('connect', <String, Object?>{
      'deviceId': deviceId,
    });
  }

  @override
  Future<void> disconnect(String deviceId) async {
    await methodChannel.invokeMethod<void>('disconnect', <String, Object?>{
      'deviceId': deviceId,
    });
  }

  @override
  Stream<ConnectionStateUpdate> deviceConnectionState(String deviceId) {
    return connectionStateEventChannel
        .receiveBroadcastStream(<String, Object?>{
          'deviceId': deviceId,
        })
        .map((event) => ConnectionStateUpdate.fromJson(
              Map<Object?, Object?>.from(event as Map<Object?, Object?>),
            ))
        .where((update) => update.deviceId == deviceId);
  }

  @override
  Future<List<BleService>> discoverServices(String deviceId) async {
    final rawServices = await methodChannel.invokeMethod<List<Object?>>(
      'discoverServices',
      <String, Object?>{'deviceId': deviceId},
    );

    return rawServices
            ?.cast<Map<Object?, Object?>>()
            .map(BleService.fromJson)
            .toList() ??
        [];
  }

  @override
  Future<List<int>> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    final rawValue = await methodChannel.invokeMethod<List<Object?>>(
      'readCharacteristic',
      <String, Object?>{
        'deviceId': deviceId,
        'serviceUuid': serviceUuid,
        'characteristicUuid': characteristicUuid,
      },
    );

    return rawValue?.cast<int>().toList() ?? [];
  }

  @override
  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    bool withResponse = true,
  }) async {
    await methodChannel.invokeMethod<void>('writeCharacteristic', <String, Object?>{
      'deviceId': deviceId,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
      'value': value,
      'withResponse': withResponse,
    });
  }

  @override
  Stream<CharacteristicValue> subscribeToCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) {
    return Stream.multi((controller) {
      final arguments = <String, Object?>{
        'deviceId': deviceId,
        'serviceUuid': serviceUuid,
        'characteristicUuid': characteristicUuid,
      };

      final subscription = notificationEventChannel
          .receiveBroadcastStream(arguments)
          .listen(
        (event) {
          final value = CharacteristicValue.fromJson(
            Map<Object?, Object?>.from(event as Map<Object?, Object?>),
          );
          if (value.deviceId == deviceId &&
              value.serviceUuid == serviceUuid &&
              value.characteristicUuid == characteristicUuid) {
            controller.add(value);
          }
        },
        onError: controller.addError,
        onDone: controller.close,
      );

      methodChannel.invokeMethod<void>('setNotification', arguments).catchError(controller.addError);

      controller.onCancel = () async {
        await subscription.cancel();
      };
    });
  }
}
