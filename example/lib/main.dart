import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_ble/flutter_ble.dart';

void main() {
  runApp(const BleExampleApp());
}

class BleExampleApp extends StatelessWidget {
  const BleExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Flutter BLE Example',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
      home: const BleHomePage(),
    );
  }
}

class BleHomePage extends StatefulWidget {
  const BleHomePage({super.key});

  @override
  State<BleHomePage> createState() => _BleHomePageState();
}

class _BleHomePageState extends State<BleHomePage> {
  final FlutterBle _ble = FlutterBle();

  final Map<String, BleDevice> _devices = <String, BleDevice>{};
  final Map<String, StreamSubscription<CharacteristicValue>>
      _notificationSubscriptions =
      <String, StreamSubscription<CharacteristicValue>>{};
  final Map<String, List<int>> _latestValues = <String, List<int>>{};
  final List<String> _logs = <String>[];

  final TextEditingController _writeController =
      TextEditingController(text: '01 02 03');
  final TextEditingController _mtuController =
      TextEditingController(text: '185');

  StreamSubscription<ScanResult>? _scanSubscription;
  StreamSubscription<ConnectionStateUpdate>? _connectionSubscription;

  List<BleService> _services = <BleService>[];
  BleAdapterState _adapterState = BleAdapterState.unknown;
  bool _isSupported = true;
  String _adapterName = '-';
  String? _connectedDeviceId;
  String _status = 'Initializing';
  bool _permissionsGranted = true;
  bool _isScanning = false;
  int? _negotiatedMtu;

  @override
  void initState() {
    super.initState();
    _connectionSubscription = _ble.connectionStateStream().listen(
          _onConnectionStateUpdate,
          onError: (Object error) => _log('Connection stream error: $error'),
        );
    unawaited(_initialize());
  }

  @override
  void dispose() {
    unawaited(_stopScan());
    unawaited(_cancelAllNotifications());
    _scanSubscription?.cancel();
    _connectionSubscription?.cancel();
    _writeController.dispose();
    _mtuController.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    await _refreshAdapterState();
    await _refreshAdapterInfo();
    await _refreshPermissions();
    _setStatus('Ready');
  }

  Future<void> _refreshAdapterState() async {
    try {
      final BleAdapterState state = await _ble.getAdapterState();
      if (!mounted) return;
      setState(() => _adapterState = state);
      _log('Adapter state: ${state.name}');
    } catch (error) {
      _log('Failed to read adapter state: $error');
    }
  }

  Future<void> _refreshAdapterInfo() async {
    try {
      final bool supported = await _ble.isSupported;
      final String name = await _ble.adapterName;
      if (!mounted) return;
      setState(() {
        _isSupported = supported;
        _adapterName = name;
      });
      _log('Adapter supported: $supported, name: $name');
    } catch (error) {
      _log('Failed to read adapter info: $error');
    }
  }

  Future<void> _refreshPermissions() async {
    try {
      final bool granted = await _ble.checkPermissions();
      if (!mounted) return;
      setState(() => _permissionsGranted = granted);
      _log('Permissions granted: $granted');
    } catch (error) {
      _log('Permission check failed: $error');
    }
  }

  Future<void> _requestPermissions() async {
    try {
      final bool granted = await _ble.requestPermissions();
      if (!mounted) return;
      setState(() => _permissionsGranted = granted);
      _log('Permission request result: $granted');
    } catch (error) {
      _log('Permission request failed: $error');
    }
  }

  Future<void> _startScan() async {
    if (_isScanning) return;
    _setStatus('Scanning...');

    await _scanSubscription?.cancel();
    _scanSubscription = _ble.scanForDevices().listen(
      (ScanResult result) {
        final BleDevice device = result.device;
        final String key = _ble.normalizeDeviceId(device.id);
        setState(() {
          _devices[key] = device;
        });
      },
      onError: (Object error) {
        _log('Scan error: $error');
        if (!mounted) return;
        setState(() => _isScanning = false);
      },
    );

    if (!mounted) return;
    setState(() => _isScanning = true);
  }

  Future<void> _stopScan() async {
    try {
      await _ble.stopScan();
    } catch (error) {
      _log('Stop scan failed: $error');
    }
    if (!mounted) return;
    setState(() => _isScanning = false);
  }

  Future<void> _connectToDevice(BleDevice device) async {
    await _stopScan();
    final String deviceId = device.id;
    _setStatus('Connecting to $deviceId');
    try {
      await _ble.connect(deviceId);
      if (!mounted) return;
      setState(() {
        _connectedDeviceId = deviceId;
        _services = <BleService>[];
        _negotiatedMtu = null;
      });
      _log('Connected to $deviceId');
      _setStatus('Connected');
    } catch (error) {
      _log('Connect failed for $deviceId: $error');
      _setStatus('Connect failed');
    }
  }

  Future<void> _disconnectCurrentDevice() async {
    final String? deviceId = _connectedDeviceId;
    if (deviceId == null) return;
    try {
      await _ble.disconnect(deviceId);
      _log('Disconnect requested for $deviceId');
    } catch (error) {
      _log('Disconnect failed for $deviceId: $error');
    }
  }

  Future<void> _discoverServices() async {
    final String? deviceId = _connectedDeviceId;
    if (deviceId == null) return;
    _setStatus('Discovering services...');
    try {
      final List<BleService> services = await _ble.discoverServices(deviceId);
      if (!mounted) return;
      setState(() => _services = services);
      _log('Discovered ${services.length} services on $deviceId');
      _setStatus('Services discovered');
    } catch (error) {
      _log('Service discovery failed: $error');
      _setStatus('Service discovery failed');
    }
  }

  Future<void> _requestMtu() async {
    final String? deviceId = _connectedDeviceId;
    if (deviceId == null) return;
    final int? mtu = int.tryParse(_mtuController.text.trim());
    if (mtu == null || mtu < 23) {
      _log('Invalid MTU value: ${_mtuController.text}');
      return;
    }

    try {
      final int negotiated = await _ble.requestMtu(deviceId, mtu);
      if (!mounted) return;
      setState(() => _negotiatedMtu = negotiated);
      _log('MTU requested $mtu, negotiated $negotiated');
    } catch (error) {
      _log('Request MTU failed: $error');
    }
  }

  Future<void> _readCharacteristic(BleCharacteristic characteristic) async {
    final String? deviceId = _connectedDeviceId;
    if (deviceId == null) return;
    try {
      final List<int> value = await _ble.readCharacteristic(
        deviceId,
        characteristic.serviceUuid,
        characteristic.uuid,
      );
      if (!mounted) return;
      setState(() =>
          _latestValues[_characteristicKey(deviceId, characteristic)] = value);
      _log('Read ${characteristic.uuid}: ${_formatBytes(value)}');
    } catch (error) {
      _log('Read failed for ${characteristic.uuid}: $error');
    }
  }

  Future<void> _writeCharacteristic(BleCharacteristic characteristic) async {
    final String? deviceId = _connectedDeviceId;
    if (deviceId == null) return;
    try {
      final List<int> payload = _parsePayload(_writeController.text);
      await _ble.writeCharacteristic(
        deviceId,
        characteristic.serviceUuid,
        characteristic.uuid,
        payload,
      );
      _log('Write ${characteristic.uuid}: ${_formatBytes(payload)}');
    } catch (error) {
      _log('Write failed for ${characteristic.uuid}: $error');
    }
  }

  Future<void> _toggleNotification(BleCharacteristic characteristic) async {
    final String? deviceId = _connectedDeviceId;
    if (deviceId == null) return;
    final String key = _characteristicKey(deviceId, characteristic);
    final StreamSubscription<CharacteristicValue>? existing =
        _notificationSubscriptions[key];
    if (existing != null) {
      await existing.cancel();
      _notificationSubscriptions.remove(key);
      if (!mounted) return;
      setState(() {});
      _log('Notification stopped for ${characteristic.uuid}');
      return;
    }

    final StreamSubscription<CharacteristicValue> subscription = _ble
        .subscribeToCharacteristic(
      deviceId,
      characteristic.serviceUuid,
      characteristic.uuid,
    )
        .listen(
      (CharacteristicValue event) {
        if (!mounted) return;
        setState(() {
          _latestValues[key] = event.value;
        });
      },
      onError: (Object error) {
        _log('Notification error for ${characteristic.uuid}: $error');
      },
    );

    _notificationSubscriptions[key] = subscription;
    if (!mounted) return;
    setState(() {});
    _log('Notification started for ${characteristic.uuid}');
  }

  Future<void> _cancelAllNotifications() async {
    final List<StreamSubscription<CharacteristicValue>> subscriptions =
        _notificationSubscriptions.values.toList();
    _notificationSubscriptions.clear();
    for (final StreamSubscription<CharacteristicValue> subscription
        in subscriptions) {
      await subscription.cancel();
    }
  }

  void _onConnectionStateUpdate(ConnectionStateUpdate update) {
    _log('Connection ${update.deviceId}: ${update.connectionState.name}');
    if (!mounted) return;
    if (update.connectionState == BleConnectionState.disconnected &&
        _connectedDeviceId != null &&
        _ble.normalizeDeviceId(update.deviceId) ==
            _ble.normalizeDeviceId(_connectedDeviceId!)) {
      unawaited(_cancelAllNotifications());
      setState(() {
        _connectedDeviceId = null;
        _services = <BleService>[];
        _negotiatedMtu = null;
      });
      _setStatus('Disconnected');
    }
  }

  String _characteristicKey(String deviceId, BleCharacteristic characteristic) {
    return '${_ble.normalizeDeviceId(deviceId)}|${characteristic.serviceUuid}|${characteristic.uuid}';
  }

  List<int> _parsePayload(String input) {
    final String trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Payload cannot be empty');
    }

    final List<int> bytes = <int>[];
    final List<String> tokens = trimmed.split(RegExp(r'[\s,]+'));
    for (final String token in tokens) {
      if (token.isEmpty) continue;
      final bool hasHexPrefix =
          token.startsWith('0x') || token.startsWith('0X');
      final String normalized = hasHexPrefix ? token.substring(2) : token;
      final int value = int.parse(
        normalized,
        radix:
            hasHexPrefix || RegExp(r'[a-fA-F]').hasMatch(normalized) ? 16 : 10,
      );
      if (value < 0 || value > 255) {
        throw FormatException('Byte out of range: $value');
      }
      bytes.add(value);
    }
    if (bytes.isEmpty) {
      throw const FormatException('Payload cannot be empty');
    }
    return bytes;
  }

  String _formatBytes(List<int>? value) {
    if (value == null || value.isEmpty) {
      return '[]';
    }
    return value.map((int b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
  }

  void _setStatus(String status) {
    if (!mounted) return;
    setState(() => _status = status);
  }

  void _log(String message) {
    if (!mounted) return;
    final DateTime now = DateTime.now();
    final String timestamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    setState(() {
      _logs.insert(0, '[$timestamp] $message');
      if (_logs.length > 200) {
        _logs.removeRange(200, _logs.length);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<BleDevice> discovered = _devices.values.toList()
      ..sort((BleDevice a, BleDevice b) {
        final int ar = a.rssi ?? -999;
        final int br = b.rssi ?? -999;
        return br.compareTo(ar);
      });

    return Scaffold(
      appBar: AppBar(title: const Text('Flutter BLE Example')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text('Status: $_status'),
                      Text('Adapter: ${_adapterState.name}'),
                      Text('Adapter name: $_adapterName'),
                      Text('Adapter supported: $_isSupported'),
                      Text(
                          'Permissions: ${_permissionsGranted ? 'granted' : 'missing'}'),
                      Text('Connected device: ${_connectedDeviceId ?? '-'}'),
                      Text('Negotiated MTU: ${_negotiatedMtu ?? '-'}'),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          ElevatedButton(
                            onPressed: _refreshAdapterState,
                            child: const Text('Refresh State'),
                          ),
                          ElevatedButton(
                            onPressed: () async {
                              try {
                                await _ble.turnOn();
                                await _refreshAdapterState();
                                _log('Requested Bluetooth enable');
                              } catch (error) {
                                _log('Turn on failed: $error');
                              }
                            },
                            child: const Text('Turn On Bluetooth'),
                          ),
                          ElevatedButton(
                            onPressed: _requestPermissions,
                            child: const Text('Request Permissions'),
                          ),
                          ElevatedButton(
                            onPressed: _isScanning ? _stopScan : _startScan,
                            child:
                                Text(_isScanning ? 'Stop Scan' : 'Start Scan'),
                          ),
                          ElevatedButton(
                            onPressed: _connectedDeviceId == null
                                ? null
                                : _disconnectCurrentDevice,
                            child: const Text('Disconnect'),
                          ),
                          ElevatedButton(
                            onPressed: _connectedDeviceId == null
                                ? null
                                : _discoverServices,
                            child: const Text('Discover Services'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: <Widget>[
                          SizedBox(
                            width: 100,
                            child: TextField(
                              controller: _mtuController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: 'MTU',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed:
                                _connectedDeviceId == null ? null : _requestMtu,
                            child: const Text('Set MTU'),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: TextField(
                              controller: _writeController,
                              decoration: const InputDecoration(
                                labelText:
                                    'Write bytes (hex/dec, e.g. 01 02 03)',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(
                  children: <Widget>[
                    Text('Discovered devices (${discovered.length})',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    ...discovered.map((BleDevice device) {
                      final bool isConnected = _connectedDeviceId != null &&
                          _ble.normalizeDeviceId(_connectedDeviceId!) ==
                              _ble.normalizeDeviceId(device.id);
                      return Card(
                        child: ListTile(
                          title: Text(device.name?.isNotEmpty == true
                              ? device.name!
                              : '(unnamed)'),
                          subtitle:
                              Text('${device.id}\nRSSI: ${device.rssi ?? '-'}'),
                          isThreeLine: true,
                          trailing: isConnected
                              ? OutlinedButton(
                                  onPressed: _disconnectCurrentDevice,
                                  child: const Text('Disconnect'),
                                )
                              : ElevatedButton(
                                  onPressed: () => _connectToDevice(device),
                                  child: const Text('Connect'),
                                ),
                        ),
                      );
                    }),
                    const SizedBox(height: 12),
                    Text('Services (${_services.length})',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    ..._services.map((BleService service) {
                      return Card(
                        child: ExpansionTile(
                          title: Text(service.uuid),
                          subtitle: Text(
                              '${service.characteristics.length} characteristics'),
                          children: service.characteristics
                              .map((BleCharacteristic characteristic) {
                            final String key = _connectedDeviceId == null
                                ? ''
                                : _characteristicKey(
                                    _connectedDeviceId!, characteristic);
                            final bool subscribed =
                                _notificationSubscriptions.containsKey(key);
                            final String latest =
                                _formatBytes(_latestValues[key]);
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                      'Characteristic: ${characteristic.uuid}'),
                                  Text(
                                      'Properties: ${characteristic.properties}'),
                                  Text('Latest value: $latest'),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: <Widget>[
                                      OutlinedButton(
                                        onPressed: () =>
                                            _readCharacteristic(characteristic),
                                        child: const Text('Read'),
                                      ),
                                      OutlinedButton(
                                        onPressed: () =>
                                            _toggleNotification(characteristic),
                                        child: Text(subscribed
                                            ? 'Unsubscribe'
                                            : 'Subscribe'),
                                      ),
                                      OutlinedButton(
                                        onPressed: () => _writeCharacteristic(
                                            characteristic),
                                        child: const Text('Write'),
                                      ),
                                    ],
                                  ),
                                  const Divider(),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      );
                    }),
                    const SizedBox(height: 12),
                    Text('Logs',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Container(
                      constraints:
                          const BoxConstraints(minHeight: 120, maxHeight: 220),
                      decoration: BoxDecoration(
                        border:
                            Border.all(color: Theme.of(context).dividerColor),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: ListView.builder(
                        itemCount: _logs.length,
                        itemBuilder: (BuildContext context, int index) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            child: Text(_logs[index]),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
