class BleDevice {
  final String id;
  final String? name;
  final int? rssi;
  final List<String> serviceUuids;
  final Map<String, List<int>> manufacturerData;

  BleDevice({
    required this.id,
    this.name,
    this.rssi,
    this.serviceUuids = const [],
    this.manufacturerData = const {},
  });

  factory BleDevice.fromJson(Map<Object?, Object?> json) {
    return BleDevice(
      id: json['id'] as String,
      name: json['name'] as String?,
      rssi: json['rssi'] as int?,
      serviceUuids: (json['serviceUuids'] as List<Object?>?)?.cast<String>().toList() ?? [],
      manufacturerData: (json['manufacturerData'] as Map<Object?, Object?>?)
              ?.map((key, value) => MapEntry(
                    key as String,
                    (value as List<Object?>).cast<int>().toList(),
                  )) ??
          {},
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'rssi': rssi,
        'serviceUuids': serviceUuids,
        'manufacturerData': manufacturerData,
      };
}

class ScanResult {
  final BleDevice device;
  final int? rssi;

  ScanResult({required this.device, this.rssi});

  factory ScanResult.fromJson(Map<Object?, Object?> json) {
    return ScanResult(
      device: BleDevice.fromJson(json['device'] as Map<Object?, Object?>),
      rssi: json['rssi'] as int?,
    );
  }

  Map<String, Object?> toJson() => {
        'device': device.toJson(),
        'rssi': rssi,
      };
}

class BleCharacteristic {
  final String uuid;
  final String serviceUuid;
  final int properties;

  BleCharacteristic({
    required this.uuid,
    required this.serviceUuid,
    required this.properties,
  });

  factory BleCharacteristic.fromJson(Map<Object?, Object?> json) {
    return BleCharacteristic(
      uuid: json['uuid'] as String,
      serviceUuid: json['serviceUuid'] as String,
      properties: json['properties'] as int,
    );
  }

  Map<String, Object?> toJson() => {
        'uuid': uuid,
        'serviceUuid': serviceUuid,
        'properties': properties,
      };
}

class BleService {
  final String uuid;
  final List<BleCharacteristic> characteristics;

  BleService({required this.uuid, this.characteristics = const []});

  factory BleService.fromJson(Map<Object?, Object?> json) {
    return BleService(
      uuid: json['uuid'] as String,
      characteristics: (json['characteristics'] as List<Object?>?)
              ?.cast<Map<Object?, Object?>>()
              .map(BleCharacteristic.fromJson)
              .toList() ??
          [],
    );
  }

  Map<String, Object?> toJson() => {
        'uuid': uuid,
        'characteristics': characteristics.map((c) => c.toJson()).toList(),
      };
}

enum BleConnectionState {
  disconnected,
  connecting,
  connected,
  disconnecting,
}

enum BleAdapterState {
  unknown,
  resetting,
  unsupported,
  unauthorized,
  poweredOff,
  poweredOn,
}

enum LogLevel {
  none,
  error,
  warning,
  info,
  debug,
  verbose,
}

class PhySupport {
  final bool le2M;
  final bool leCoded;

  PhySupport({
    required this.le2M,
    required this.leCoded,
  });

  factory PhySupport.fromJson(Map<Object?, Object?> json) {
    return PhySupport(
      le2M: json['le2M'] as bool? ?? false,
      leCoded: json['leCoded'] as bool? ?? false,
    );
  }

  Map<String, Object?> toJson() => {
        'le2M': le2M,
        'leCoded': leCoded,
      };
}

String normalizeDeviceId(String deviceId) {
  return deviceId.trim().toLowerCase();
}

class ConnectionStateUpdate {
  final String deviceId;
  final BleConnectionState connectionState;

  ConnectionStateUpdate({
    required this.deviceId,
    required this.connectionState,
  });

  factory ConnectionStateUpdate.fromJson(Map<Object?, Object?> json) {
    return ConnectionStateUpdate(
      deviceId: json['deviceId'] as String,
      connectionState: _connectionStateFromString(json['connectionState'] as String),
    );
  }

  Map<String, Object?> toJson() => {
        'deviceId': deviceId,
        'connectionState': connectionState.name,
      };
}

class CharacteristicValue {
  final String deviceId;
  final String serviceUuid;
  final String characteristicUuid;
  final List<int> value;

  CharacteristicValue({
    required this.deviceId,
    required this.serviceUuid,
    required this.characteristicUuid,
    required this.value,
  });

  factory CharacteristicValue.fromJson(Map<Object?, Object?> json) {
    return CharacteristicValue(
      deviceId: json['deviceId'] as String,
      serviceUuid: json['serviceUuid'] as String,
      characteristicUuid: json['characteristicUuid'] as String,
      value: (json['value'] as List<Object?>).cast<int>().toList(),
    );
  }

  Map<String, Object?> toJson() => {
        'deviceId': deviceId,
        'serviceUuid': serviceUuid,
        'characteristicUuid': characteristicUuid,
        'value': value,
      };
}

BleConnectionState _connectionStateFromString(String state) {
  switch (state) {
    case 'connecting':
      return BleConnectionState.connecting;
    case 'connected':
      return BleConnectionState.connected;
    case 'disconnecting':
      return BleConnectionState.disconnecting;
    case 'disconnected':
    default:
      return BleConnectionState.disconnected;
  }
}

BleAdapterState bleAdapterStateFromString(String state) {
  switch (state) {
    case 'resetting':
      return BleAdapterState.resetting;
    case 'unsupported':
      return BleAdapterState.unsupported;
    case 'unauthorized':
      return BleAdapterState.unauthorized;
    case 'poweredOff':
      return BleAdapterState.poweredOff;
    case 'poweredOn':
      return BleAdapterState.poweredOn;
    case 'unknown':
    default:
      return BleAdapterState.unknown;
  }
}
