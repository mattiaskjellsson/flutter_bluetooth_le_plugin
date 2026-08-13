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

  final Map<String, Stream<ScanResult>> _scanStreams = {};
  Stream<ConnectionStateUpdate>? _sharedConnectionStateStream;
  Stream<CharacteristicValue>? _sharedNotificationStream;
  final Map<String, Future<void>> _deviceWriteQueues = {};

  String _scanKey(List<String>? serviceUuids) {
    if (serviceUuids == null || serviceUuids.isEmpty) {
      return 'all';
    }
    final sorted = List<String>.from(serviceUuids)..sort();
    return sorted.join(',');
  }

  @override
  Future<String?> getPlatformVersion() async {
    return methodChannel.invokeMethod<String>('getPlatformVersion');
  }

  @override
  Stream<ScanResult> scanForDevices({List<String>? serviceUuids}) {
    final key = _scanKey(serviceUuids);
    final arguments = <String, Object?>{
      'serviceUuids': serviceUuids,
    };

    return _scanStreams.putIfAbsent(
      key,
      () => scanEventChannel
          .receiveBroadcastStream(arguments)
          .map((event) {
            return ScanResult.fromJson(
              Map<Object?, Object?>.from(event as Map<Object?, Object?>),
            );
          })
          .asBroadcastStream(
            onListen: (StreamSubscription<dynamic>? subscription) {
              methodChannel
                  .invokeMethod<void>('startScan', arguments)
                  .catchError((Object error, StackTrace stack) {
                FlutterError.reportError(
                  FlutterErrorDetails(
                    exception: error,
                    stack: stack,
                    library: 'flutter_ble',
                    context: ErrorDescription('while starting scan'),
                  ),
                );
              });
            },
            onCancel: (StreamSubscription<dynamic>? subscription) {
              methodChannel.invokeMethod<void>('stopScan').catchError(
                (Object error, StackTrace stack) {
                  FlutterError.reportError(
                    FlutterErrorDetails(
                      exception: error,
                      stack: stack,
                      library: 'flutter_ble',
                      context: ErrorDescription('while stopping scan'),
                    ),
                  );
                },
              );
            },
          ),
    );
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
  Future<BleAdapterState> getAdapterState() async {
    final state = await methodChannel.invokeMethod<String>('getAdapterState');
    return bleAdapterStateFromString(state ?? 'unknown');
  }

  @override
  Future<int> requestMtu(String deviceId, int mtu) async {
    final negotiatedMtu = await methodChannel.invokeMethod<int>(
      'requestMtu',
      <String, Object?>{
        'deviceId': deviceId,
        'mtu': mtu,
      },
    );
    return negotiatedMtu ?? mtu;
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
  Stream<ConnectionStateUpdate> connectionStateStream() {
    _sharedConnectionStateStream ??= connectionStateEventChannel
        .receiveBroadcastStream()
        .map((event) => ConnectionStateUpdate.fromJson(
              Map<Object?, Object?>.from(event as Map<Object?, Object?>),
            ))
        .asBroadcastStream();
 
    return _sharedConnectionStateStream!;
  }

  @override
  Stream<ConnectionStateUpdate> deviceConnectionState(String deviceId) {
    return connectionStateStream().where((update) => update.deviceId == deviceId);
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
    final arguments = <String, Object?>{
      'deviceId': deviceId,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
      'value': value,
      'withResponse': withResponse,
    };

    final previousQueue = _deviceWriteQueues[deviceId] ?? Future<void>.value();
    final writeFuture = previousQueue
        .catchError((Object _) {})
        .then((_) => methodChannel.invokeMethod<void>('writeCharacteristic', arguments));

    late final Future<void> queueTail;
    queueTail = writeFuture
        .catchError((Object error, StackTrace stackTrace) {})
        .whenComplete(() {
      if (identical(_deviceWriteQueues[deviceId], queueTail)) {
        _deviceWriteQueues.remove(deviceId);
      }
    });
    _deviceWriteQueues[deviceId] = queueTail;

    await writeFuture;
  }

  @override
  Stream<CharacteristicValue> subscribeToCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) {
    final arguments = <String, Object?>{
      'deviceId': deviceId,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
    };

    _sharedNotificationStream ??= notificationEventChannel
        .receiveBroadcastStream()
        .map((event) => CharacteristicValue.fromJson(
              Map<Object?, Object?>.from(event as Map<Object?, Object?>),
            ))
        .asBroadcastStream();

    return Stream.multi((controller) {
      final subscription = _sharedNotificationStream!.listen(
        (value) {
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
