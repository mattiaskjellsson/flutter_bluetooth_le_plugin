import Flutter
import UIKit
import CoreBluetooth

private let clientCharacteristicConfigUUID = CBUUID(string: "00002902-0000-1000-8000-00805f9b34fb")

private enum Log {
  static func d(_ message: String) {
    print("[FlutterBlePlugin] \(message)")
  }
}

public class FlutterBlePlugin: NSObject, FlutterPlugin {
  private var channel: FlutterMethodChannel?
  private var scanEventChannel: FlutterEventChannel?
  private var connectionStateEventChannel: FlutterEventChannel?
  private var notificationEventChannel: FlutterEventChannel?

  private var scanSink: FlutterEventSink?
  private var connectionStateSink: FlutterEventSink?
  private var notificationSink: FlutterEventSink?

  private var centralManager: CBCentralManager!
  private var peripherals = [UUID: CBPeripheral]()
  private var connectResults = [String: FlutterResult]()
  private var discoverResults = [String: FlutterResult]()
  private var pendingCharacteristicDiscovery = [String: Int]()
  private var readResults = [String: FlutterResult]()
  private var writeResults = [String: FlutterResult]()
  private var notifyResults = [String: FlutterResult]()
  private var writeInProgress = Set<String>()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = FlutterBlePlugin()
    instance.channel = FlutterMethodChannel(name: "flutter_ble", binaryMessenger: registrar.messenger())
    instance.scanEventChannel = FlutterEventChannel(name: "flutter_ble/scan", binaryMessenger: registrar.messenger())
    instance.connectionStateEventChannel = FlutterEventChannel(name: "flutter_ble/connection_state", binaryMessenger: registrar.messenger())
    instance.notificationEventChannel = FlutterEventChannel(name: "flutter_ble/notifications", binaryMessenger: registrar.messenger())

    registrar.addMethodCallDelegate(instance, channel: instance.channel!)
    instance.scanEventChannel?.setStreamHandler(StreamHandler(handler: instance, type: .scan))
    instance.connectionStateEventChannel?.setStreamHandler(StreamHandler(handler: instance, type: .connection))
    instance.notificationEventChannel?.setStreamHandler(StreamHandler(handler: instance, type: .notification))

    instance.centralManager = CBCentralManager(delegate: instance, queue: nil)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getPlatformVersion":
      result("iOS " + UIDevice.current.systemVersion)
    case "startScan":
      startScan(call.arguments as? [String: Any], result: result)
    case "stopScan":
      stopScan(result: result)
    case "connect":
      connect(call.arguments as? [String: Any], result: result)
    case "disconnect":
      disconnect(call.arguments as? [String: Any], result: result)
    case "discoverServices":
      discoverServices(call.arguments as? [String: Any], result: result)
    case "readCharacteristic":
      readCharacteristic(call.arguments as? [String: Any], result: result)
    case "writeCharacteristic":
      writeCharacteristic(call.arguments as? [String: Any], result: result)
    case "setNotification":
      setNotification(call.arguments as? [String: Any], result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startScan(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard centralManager.state == .poweredOn else {
      result(FlutterError(code: "bluetooth_not_ready", message: "Bluetooth is not powered on.", details: nil))
      return
    }

    if let scanSink = scanSink {
      Log.d("scan already running")
    }

    let serviceUuids = (arguments?
      ["serviceUuids"] as? [String])?.compactMap(CBUUID.init(string:))
    Log.d("Starting scan with services: \(serviceUuids ?? [])")
    centralManager.scanForPeripherals(withServices: serviceUuids, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    result(nil)
  }

  private func stopScan(result: @escaping FlutterResult) {
    centralManager.stopScan()
    Log.d("Stopped scan")
    result(nil)
  }

  private func connect(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard centralManager.state == .poweredOn else {
      result(FlutterError(code: "bluetooth_not_ready", message: "Bluetooth is not powered on.", details: nil))
      return
    }

    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId) else {
      result(FlutterError(code: "invalid_arguments", message: "Device ID is invalid.", details: nil))
      return
    }

    let peripheral = peripheralForIdentifier(uuid)
    guard let peripheralToConnect = peripheral else {
      result(FlutterError(code: "not_found", message: "Peripheral not found.", details: nil))
      return
    }

    Log.d("Connecting to peripheral \(deviceId)")
    peripheralToConnect.delegate = self
    connectResults[deviceId] = result
    connectionStateSink?(eventData(deviceId: deviceId, state: "connecting"))
    centralManager.connect(peripheralToConnect, options: nil)
  }

  private func disconnect(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let peripheral = peripherals[uuid] else {
      result(FlutterError(code: "not_connected", message: "Device is not connected.", details: nil))
      return
    }

    Log.d("Disconnecting peripheral \(deviceId)")
    centralManager.cancelPeripheralConnection(peripheral)
    result(nil)
  }

  private func discoverServices(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let peripheral = peripherals[uuid] else {
      result(FlutterError(code: "not_connected", message: "Device is not connected.", details: nil))
      return
    }

    let requestKey = deviceId
    Log.d("Discovering services for \(deviceId)")
    discoverResults[requestKey] = result
    peripheral.discoverServices(nil)
  }

  private func readCharacteristic(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let serviceUuid = arguments?["serviceUuid"] as? String,
          let characteristicUuid = arguments?["characteristicUuid"] as? String,
          let peripheral = peripherals[uuid],
          let characteristic = findCharacteristic(
            peripheral: peripheral,
            serviceUuid: serviceUuid,
            characteristicUuid: characteristicUuid
          ) else {
      result(FlutterError(code: "invalid_arguments", message: "Invalid readCharacteristic arguments.", details: nil))
      return
    }

    readResults[requestKey(deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid)] = result
    peripheral.readValue(for: characteristic)
  }

  private func writeCharacteristic(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let serviceUuid = arguments?["serviceUuid"] as? String,
          let characteristicUuid = arguments?["characteristicUuid"] as? String,
          let value = arguments?["value"] as? [Int],
          let peripheral = peripherals[uuid],
          let characteristic = findCharacteristic(
            peripheral: peripheral,
            serviceUuid: serviceUuid,
            characteristicUuid: characteristicUuid
          ) else {
      result(FlutterError(code: "invalid_arguments", message: "Invalid writeCharacteristic arguments.", details: nil))
      return
    }

    let requestKey = requestKey(deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid)
    if writeInProgress.contains(requestKey) {
      result(FlutterError(code: "write_in_progress", message: "A write to this characteristic is already in progress.", details: nil))
      return
    }

    let data = Data(value.map { UInt8($0) })
    let withResponse = arguments?["withResponse"] as? Bool ?? true
    let type: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
    writeInProgress.insert(requestKey)
    writeResults[requestKey] = result
    Log.d("Starting write for \(requestKey)")
    if !peripheral.writeValue(data, for: characteristic, type: type) {
      writeInProgress.remove(requestKey)
      writeResults.removeValue(forKey: requestKey)
      result(FlutterError(code: "write_failed", message: "Characteristic write failed to start.", details: nil))
    }
  }

  private func setNotification(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let serviceUuid = arguments?["serviceUuid"] as? String,
          let characteristicUuid = arguments?["characteristicUuid"] as? String,
          let peripheral = peripherals[uuid],
          let characteristic = findCharacteristic(
            peripheral: peripheral,
            serviceUuid: serviceUuid,
            characteristicUuid: characteristicUuid
          ) else {
      result(FlutterError(code: "invalid_arguments", message: "Invalid setNotification arguments.", details: nil))
      return
    }

    let requestKey = requestKey(deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid)
    notifyResults[requestKey] = result
    Log.d("Enabling notifications for \(requestKey)")
    if !peripheral.setNotifyValue(true, for: characteristic) {
      notifyResults.removeValue(forKey: requestKey)
      result(FlutterError(code: "notify_failed", message: "Failed to start setting notification.", details: nil))
      return
    }
  }

  private func peripheralForIdentifier(_ uuid: UUID) -> CBPeripheral? {
    if let peripheral = peripherals[uuid] {
      return peripheral
    }
    let found = centralManager.retrievePeripherals(withIdentifiers: [uuid]).first
    if let found = found {
      peripherals[uuid] = found
    }
    return found
  }

  private func findCharacteristic(
    peripheral: CBPeripheral,
    serviceUuid: String,
    characteristicUuid: String,
  ) -> CBCharacteristic? {
    return peripheral.services?.first(where: { $0.uuid.uuidString == serviceUuid })?
      .characteristics?.first(where: { $0.uuid.uuidString == characteristicUuid })
  }

  private func requestKey(deviceId: String, serviceUuid: String, characteristicUuid: String) -> String {
    return "\(deviceId)|\(serviceUuid)|\(characteristicUuid)"
  }

  private func cleanupPeripheral(deviceId: String) {
    if let uuid = UUID(uuidString: deviceId) {
      peripherals.removeValue(forKey: uuid)
    }
    pendingCharacteristicDiscovery.removeValue(forKey: deviceId)
    discoverResults.removeValue(forKey: deviceId)

    let prefix = "\(deviceId)|"
    readResults.keys.filter { $0.hasPrefix(prefix) }.forEach { readResults.removeValue(forKey: $0) }
    writeResults.keys.filter { $0.hasPrefix(prefix) }.forEach { writeResults.removeValue(forKey: $0) }
    notifyResults.keys.filter { $0.hasPrefix(prefix) }.forEach { notifyResults.removeValue(forKey: $0) }
    writeInProgress.removeAll(where: { $0.hasPrefix(prefix) })
  }

  private func stateDescription(_ state: CBManagerState) -> String {
    switch state {
    case .unknown: return "unknown"
    case .resetting: return "resetting"
    case .unsupported: return "unsupported"
    case .unauthorized: return "unauthorized"
    case .poweredOff: return "poweredOff"
    case .poweredOn: return "poweredOn"
    @unknown default: return "unknown"
    }
  }

  private func eventData(deviceId: String, state: String) -> [String: Any] {
    return [
      "deviceId": deviceId,
      "connectionState": state,
    ]
  }

  private func createScanResult(
    peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi: NSNumber,
  ) -> [String: Any] {
    let serviceUuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString } ?? []
    var manufacturerData = [String: [Int]]()
    if let manufacturerDataValue = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
      manufacturerData["manufacturerData"] = manufacturerDataValue.map { Int($0) }
    }

    return [
      "device": [
        "id": peripheral.identifier.uuidString,
        "name": peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String,
        "rssi": rssi.intValue,
        "serviceUuids": serviceUuids,
        "manufacturerData": manufacturerData,
      ],
      "rssi": rssi.intValue,
    ]
  }

  private func createServices(_ services: [CBService]?) -> [[String: Any]] {
    return services?.map { service in
      [
        "uuid": service.uuid.uuidString,
        "characteristics": service.characteristics?.map { characteristic in
          [
            "uuid": characteristic.uuid.uuidString,
            "serviceUuid": service.uuid.uuidString,
            "properties": characteristic.properties.rawValue,
          ]
        } ?? [],
      ]
    } ?? []
  }

  private func createNotificationEvent(
    deviceId: String,
    characteristic: CBCharacteristic,
  ) -> [String: Any] {
    return [
      "deviceId": deviceId,
      "serviceUuid": characteristic.service.uuidString,
      "characteristicUuid": characteristic.uuid.uuidString,
      "value": characteristic.value?.map { Int($0) } ?? [],
    ]
  }
}

extension FlutterBlePlugin: CBCentralManagerDelegate {
  public func centralManagerDidUpdateState(_ central: CBCentralManager) {
    let stateName = stateDescription(central.state)
    Log.d("Central manager updated state: \(stateName)")
    DispatchQueue.main.async { [weak self] in
      if central.state != .poweredOn {
        self?.scanSink?(FlutterError(code: "bluetooth_off", message: "Bluetooth is not powered on.", details: nil))
        self?.peripherals.keys.forEach { uuid in
          let deviceId = uuid.uuidString
          self?.connectionStateSink?(self?.eventData(deviceId: deviceId, state: "disconnected") ?? [:])
          self?.cleanupPeripheral(deviceId: deviceId)
        }
      }
    }
  }

  public func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber,
  ) {
    peripherals[peripheral.identifier] = peripheral
    DispatchQueue.main.async { [weak self] in
      self?.scanSink?(self?.createScanResult(peripheral: peripheral, advertisementData: advertisementData, rssi: RSSI) ?? [:])
    }
  }

  public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    let deviceId = peripheral.identifier.uuidString
    DispatchQueue.main.async { [weak self] in
      self?.connectionStateSink?(self?.eventData(deviceId: deviceId, state: "connected") ?? [:])
      self?.connectResults.removeValue(forKey: deviceId)?(nil)
    }
    peripheral.delegate = self
  }

  public func centralManager(
    _ central: CBCentralManager,
    didFailToConnect peripheral: CBPeripheral,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    DispatchQueue.main.async { [weak self] in
      self?.connectionStateSink?(self?.eventData(deviceId: deviceId, state: "disconnected") ?? [:])
      self?.connectResults.removeValue(forKey: deviceId)?(
        FlutterError(code: "connect_failed", message: error?.localizedDescription ?? "Failed to connect.", details: nil)
      )
    }
  }

  public func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    Log.d("Peripheral \(deviceId) disconnected, error: \(error?.localizedDescription ?? "none")")
    DispatchQueue.main.async { [weak self] in
      self?.connectionStateSink?(self?.eventData(deviceId: deviceId, state: "disconnected") ?? [:])
      self?.cleanupPeripheral(deviceId: deviceId)
    }
  }
}

extension FlutterBlePlugin: CBPeripheralDelegate {
  public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    let deviceId = peripheral.identifier.uuidString
    guard let result = discoverResults[deviceId] else {
      return
    }

    if let error = error {
      DispatchQueue.main.async { [weak self] in
        self?.discoverResults.removeValue(forKey: deviceId)?(
          FlutterError(code: "discover_failed", message: error.localizedDescription, details: nil)
        )
      }
      return
    }

    guard let services = peripheral.services, !services.isEmpty else {
      DispatchQueue.main.async { [weak self] in
        self?.discoverResults.removeValue(forKey: deviceId)?(self?.createServices(nil) ?? [])
      }
      return
    }

    pendingCharacteristicDiscovery[deviceId] = services.count
    for service in services {
      peripheral.discoverCharacteristics(nil, for: service)
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString

    if let error = error {
      DispatchQueue.main.async { [weak self] in
        self?.discoverResults.removeValue(forKey: deviceId)?(
          FlutterError(code: "discover_failed", message: error.localizedDescription, details: nil)
        )
        self?.pendingCharacteristicDiscovery.removeValue(forKey: deviceId)
      }
      return
    }

    if var remaining = pendingCharacteristicDiscovery[deviceId] {
      remaining -= 1
      if remaining <= 0 {
        pendingCharacteristicDiscovery.removeValue(forKey: deviceId)
        DispatchQueue.main.async { [weak self] in
          self?.discoverResults.removeValue(forKey: deviceId)?(self?.createServices(peripheral.services) ?? [])
        }
      } else {
        pendingCharacteristicDiscovery[deviceId] = remaining
      }
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    let key = requestKey(deviceId: deviceId, serviceUuid: characteristic.service.uuidString, characteristicUuid: characteristic.uuid.uuidString)

    if let result = readResults.removeValue(forKey: key) {
      DispatchQueue.main.async {
        if let error = error {
          result(FlutterError(code: "read_failed", message: error.localizedDescription, details: nil))
        } else {
          result(characteristic.value?.map { Int($0) } ?? [])
        }
      }
      return
    }

    if characteristic.isNotifying {
      DispatchQueue.main.async { [weak self] in
        self?.notificationSink?(self?.createNotificationEvent(deviceId: deviceId, characteristic: characteristic) ?? [:])
      }
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didWriteValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    let key = requestKey(deviceId: deviceId, serviceUuid: characteristic.service.uuidString, characteristicUuid: characteristic.uuid.uuidString)
    writeInProgress.remove(key)
    Log.d("Write completed for \(key), error: \(error?.localizedDescription ?? "none")")

    if let result = writeResults.removeValue(forKey: key) {
      DispatchQueue.main.async {
        if let error = error {
          result(FlutterError(code: "write_failed", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
      }
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    let key = requestKey(deviceId: deviceId, serviceUuid: characteristic.service.uuidString, characteristicUuid: characteristic.uuid.uuidString)
    Log.d("Notification state updated for \(key), error: \(error?.localizedDescription ?? "none")")

    if let result = notifyResults.removeValue(forKey: key) {
      DispatchQueue.main.async {
        if let error = error {
          result(FlutterError(code: "notify_failed", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
      }
    }
  }
}

private class StreamHandler: NSObject, FlutterStreamHandler {
  enum ChannelType {
    case scan
    case connection
    case notification
  }

  private weak var handler: FlutterBlePlugin?
  private let type: ChannelType

  init(handler: FlutterBlePlugin, type: ChannelType) {
    self.handler = handler
    self.type = type
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    switch type {
    case .scan:
      handler?.scanSink = events
    case .connection:
      handler?.connectionStateSink = events
    case .notification:
      handler?.notificationSink = events
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    switch type {
    case .scan:
      handler?.scanSink = nil
    case .connection:
      handler?.connectionStateSink = nil
    case .notification:
      handler?.notificationSink = nil
    }
    return nil
  }
}
