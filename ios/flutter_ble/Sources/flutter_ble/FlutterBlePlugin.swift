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

  fileprivate var scanSink: FlutterEventSink?
  fileprivate var connectionStateSink: FlutterEventSink?
  fileprivate var notificationSink: FlutterEventSink?

  private var centralManager: CBCentralManager!
  private var peripherals = [UUID: CBPeripheral]()
  private var connectResults = [String: FlutterResult]()
  private var discoverResults = [String: FlutterResult]()
  private var pendingCharacteristicDiscovery = [String: Int]()
  private var readResults = [String: FlutterResult]()
  private var writeResults = [String: FlutterResult]()
  private var notifyResults = [String: FlutterResult]()
  private var writeInProgress = Set<String>()
  private let stateLock = NSLock()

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
    runOnMain {
      switch call.method {
      case "getPlatformVersion":
        result("iOS " + UIDevice.current.systemVersion)
      case "startScan":
        self.startScan(call.arguments as? [String: Any], result: result)
      case "stopScan":
        self.stopScan(result: result)
      case "requestPermissions":
        self.requestPermissions(result: result)
      case "checkPermissions":
        self.checkPermissions(result: result)
      case "getAdapterState":
        result(self.stateDescription(self.centralManager.state))
      case "adapterName":
        result("CoreBluetooth")
      case "setLogLevel":
        result(nil)
      case "turnOn":
        result(self.centralManager.state == .poweredOn)
      case "getPhySupport":
        result(["le2M": false, "leCoded": false])
      case "connectedDevices":
        result(self.serializeDevices(Array(self.peripherals.values)))
      case "systemDevices":
        result(self.serializeDevices(Array(self.peripherals.values)))
      case "bondedDevices":
        result(self.serializeDevices(Array(self.peripherals.values)))
      case "requestMtu":
        self.requestMtu(call.arguments as? [String: Any], result: result)
      case "connect":
        self.connect(call.arguments as? [String: Any], result: result)
      case "disconnect":
        self.disconnect(call.arguments as? [String: Any], result: result)
      case "discoverServices":
        self.discoverServices(call.arguments as? [String: Any], result: result)
      case "readCharacteristic":
        self.readCharacteristic(call.arguments as? [String: Any], result: result)
      case "writeCharacteristic":
        self.writeCharacteristic(call.arguments as? [String: Any], result: result)
      case "setNotification":
        self.setNotification(call.arguments as? [String: Any], result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func startScan(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard ensureBluetoothReady(result: result) else {
      return
    }

    if scanSink != nil {
      Log.d("scan already running")
    }

    let serviceUuids = (arguments?["serviceUuids"] as? [String])?.compactMap(CBUUID.init(string:))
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
    guard ensureBluetoothReady(result: result) else {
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
    stateLock.lock()
    connectResults[deviceId] = result
    stateLock.unlock()
    connectionStateSink?(eventData(deviceId: deviceId, state: "connecting"))
    centralManager.connect(peripheralToConnect, options: nil)
  }

  private func disconnect(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard ensureBluetoothReady(result: result) else {
      return
    }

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
    guard ensureBluetoothReady(result: result) else {
      return
    }

    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let peripheral = peripherals[uuid] else {
      result(FlutterError(code: "not_connected", message: "Device is not connected.", details: nil))
      return
    }

    let requestKey = deviceId
    Log.d("Discovering services for \(deviceId)")
    stateLock.lock()
    discoverResults[requestKey] = result
    stateLock.unlock()
    peripheral.discoverServices(nil)
  }

  private func readCharacteristic(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard ensureBluetoothReady(result: result) else {
      return
    }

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

    let requestKey = requestKey(deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid)
    stateLock.lock()
    readResults[requestKey] = result
    stateLock.unlock()
    peripheral.readValue(for: characteristic)
  }

  private func writeCharacteristic(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard ensureBluetoothReady(result: result) else {
      return
    }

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
    stateLock.lock()
    writeInProgress.insert(requestKey)
    writeResults[requestKey] = result
    stateLock.unlock()
    Log.d("Starting write for \(requestKey)")
    peripheral.writeValue(data, for: characteristic, type: type)
  }

  private func setNotification(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard ensureBluetoothReady(result: result) else {
      return
    }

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
    stateLock.lock()
    notifyResults[requestKey] = result
    stateLock.unlock()
    Log.d("Enabling notifications for \(requestKey)")
    peripheral.setNotifyValue(true, for: characteristic)
  }

  private func peripheralForIdentifier(_ uuid: UUID) -> CBPeripheral? {
    stateLock.lock()
    if let peripheral = peripherals[uuid] {
      stateLock.unlock()
      return peripheral
    }
    stateLock.unlock()
    let found = centralManager.retrievePeripherals(withIdentifiers: [uuid]).first
    if let found = found {
      stateLock.lock()
      peripherals[uuid] = found
      stateLock.unlock()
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

  private func cleanupPeripheral(deviceId: String, errorCode: String = "connection_lost", errorMessage: String = "Peripheral connection was lost.") {
    let prefix = "\(deviceId)|"
    var connectResult: FlutterResult?
    var discoverResult: FlutterResult?
    var readResultsToResolve: [FlutterResult] = []
    var writeResultsToResolve: [FlutterResult] = []
    var notifyResultsToResolve: [FlutterResult] = []

    stateLock.lock()
    if let uuid = UUID(uuidString: deviceId) {
      peripherals.removeValue(forKey: uuid)
    }
    pendingCharacteristicDiscovery.removeValue(forKey: deviceId)
    connectResult = connectResults.removeValue(forKey: deviceId)
    discoverResult = discoverResults.removeValue(forKey: deviceId)

    for key in readResults.keys.filter({ $0.hasPrefix(prefix) }) {
      if let result = readResults.removeValue(forKey: key) {
        readResultsToResolve.append(result)
      }
    }
    for key in writeResults.keys.filter({ $0.hasPrefix(prefix) }) {
      if let result = writeResults.removeValue(forKey: key) {
        writeResultsToResolve.append(result)
      }
    }
    for key in notifyResults.keys.filter({ $0.hasPrefix(prefix) }) {
      if let result = notifyResults.removeValue(forKey: key) {
        notifyResultsToResolve.append(result)
      }
    }
    for key in Array(writeInProgress).filter({ $0.hasPrefix(prefix) }) {
      writeInProgress.remove(key)
    }
    stateLock.unlock()

    let error = FlutterError(code: errorCode, message: errorMessage, details: nil)
    connectResult?(error)
    discoverResult?(error)
    readResultsToResolve.forEach { $0(error) }
    writeResultsToResolve.forEach { $0(error) }
    notifyResultsToResolve.forEach { $0(error) }
  }

  private func allTrackedDeviceIds() -> Set<String> {
    stateLock.lock()
    let peripheralIds = peripherals.keys.map(\.uuidString)
    let connectIds = connectResults.keys
    let discoverIds = discoverResults.keys
    let pendingIds = pendingCharacteristicDiscovery.keys
    let readIds = readResults.keys.compactMap { $0.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first }.map(String.init)
    let writeIds = writeResults.keys.compactMap { $0.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first }.map(String.init)
    let notifyIds = notifyResults.keys.compactMap { $0.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first }.map(String.init)
    stateLock.unlock()
    return Set(peripheralIds + connectIds + discoverIds + pendingIds + readIds + writeIds + notifyIds)
  }

  private func failAllPendingOperations(
    errorCode: String,
    errorMessage: String,
    emitDisconnectedEvent: Bool
  ) {
    let deviceIds = allTrackedDeviceIds()
    for deviceId in deviceIds {
      if emitDisconnectedEvent {
        connectionStateSink?(eventData(deviceId: deviceId, state: "disconnected"))
      }
      cleanupPeripheral(deviceId: deviceId, errorCode: errorCode, errorMessage: errorMessage)
    }
  }

  private func runOnMain(_ block: @escaping () -> Void) {
    if Thread.isMainThread {
      block()
    } else {
      DispatchQueue.main.async(execute: block)
    }
  }

  private func ensureBluetoothReady(result: FlutterResult) -> Bool {
    let state = centralManager.state
    guard state == .poweredOn else {
      result(FlutterError(code: "bluetooth_not_ready", message: "Bluetooth is not powered on.", details: nil))
      return false
    }
    return true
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

  private func serializeDevices(_ devices: [CBPeripheral]) -> [[String: Any]] {
    return devices.map { peripheral in
      [
        "id": peripheral.identifier.uuidString,
        "name": peripheral.name ?? NSNull(),
        "rssi": NSNull(),
        "serviceUuids": [],
        "manufacturerData": [:],
      ]
    }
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
        "name": peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "",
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
      "serviceUuid": characteristic.service?.uuid.uuidString ?? "",
      "characteristicUuid": characteristic.uuid.uuidString,
      "value": characteristic.value?.map { Int($0) } ?? [],
    ]
  }

  private func requestPermissions(result: @escaping FlutterResult) {
    result(centralManager.state != .unauthorized)
  }

  private func checkPermissions(result: @escaping FlutterResult) {
    result(centralManager.state != .unauthorized)
  }

  private func requestMtu(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard ensureBluetoothReady(result: result) else {
      return
    }

    guard let deviceId = arguments?["deviceId"] as? String,
          let uuid = UUID(uuidString: deviceId),
          let _ = arguments?["mtu"] as? Int,
          let peripheral = peripherals[uuid] else {
      result(FlutterError(code: "invalid_arguments", message: "Invalid requestMtu arguments.", details: nil))
      return
    }

    let negotiatedMtu = peripheral.maximumWriteValueLength(for: .withoutResponse) + 3
    result(negotiatedMtu)
  }
}

extension FlutterBlePlugin: CBCentralManagerDelegate {
  public func centralManagerDidUpdateState(_ central: CBCentralManager) {
    let stateName = stateDescription(central.state)
    Log.d("Central manager updated state: \(stateName)")
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        return
      }

      if central.state != .poweredOn {
        self.scanSink?(FlutterError(code: "bluetooth_off", message: "Bluetooth is not powered on.", details: nil))
        self.centralManager.stopScan()
        self.peripherals.values.forEach { peripheral in
          self.centralManager.cancelPeripheralConnection(peripheral)
        }
        self.failAllPendingOperations(
          errorCode: "bluetooth_off",
          errorMessage: "Bluetooth is powered off.",
          emitDisconnectedEvent: true
        )
      }
    }
  }

  public func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber,
  ) {
    stateLock.lock()
    peripherals[peripheral.identifier] = peripheral
    stateLock.unlock()
    DispatchQueue.main.async { [weak self] in
      self?.scanSink?(self?.createScanResult(peripheral: peripheral, advertisementData: advertisementData, rssi: RSSI) ?? [:])
    }
  }

  public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    let deviceId = peripheral.identifier.uuidString
    DispatchQueue.main.async { [weak self] in
      self?.connectionStateSink?(self?.eventData(deviceId: deviceId, state: "connected") ?? [:])
      self?.stateLock.lock()
      self?.connectResults.removeValue(forKey: deviceId)?(nil)
      self?.stateLock.unlock()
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
      self?.cleanupPeripheral(
        deviceId: deviceId,
        errorCode: "connect_failed",
        errorMessage: error?.localizedDescription ?? "Failed to connect."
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
      self?.cleanupPeripheral(
        deviceId: deviceId,
        errorCode: "connection_lost",
        errorMessage: error?.localizedDescription ?? "Peripheral connection was lost."
      )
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
        self?.stateLock.lock()
        self?.discoverResults.removeValue(forKey: deviceId)?(
          FlutterError(code: "discover_failed", message: error.localizedDescription, details: nil)
        )
        self?.stateLock.unlock()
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
        self?.stateLock.lock()
        self?.discoverResults.removeValue(forKey: deviceId)?(
          FlutterError(code: "discover_failed", message: error.localizedDescription, details: nil)
        )
        self?.pendingCharacteristicDiscovery.removeValue(forKey: deviceId)
        self?.stateLock.unlock()
      }
      return
    }

    stateLock.lock()
    if var remaining = pendingCharacteristicDiscovery[deviceId] {
      remaining -= 1
      if remaining <= 0 {
        pendingCharacteristicDiscovery.removeValue(forKey: deviceId)
        stateLock.unlock()
        DispatchQueue.main.async { [weak self] in
          self?.stateLock.lock()
          self?.discoverResults.removeValue(forKey: deviceId)?(self?.createServices(peripheral.services) ?? [])
          self?.stateLock.unlock()
        }
      } else {
        pendingCharacteristicDiscovery[deviceId] = remaining
        stateLock.unlock()
      }
    } else {
      stateLock.unlock()
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    let key = requestKey(deviceId: deviceId, serviceUuid: characteristic.service?.uuid.uuidString ?? "", characteristicUuid: characteristic.uuid.uuidString)

    stateLock.lock()
    let readResult = readResults.removeValue(forKey: key)
    stateLock.unlock()
    if let result = readResult {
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
    let key = requestKey(deviceId: deviceId, serviceUuid: characteristic.service?.uuid.uuidString ?? "", characteristicUuid: characteristic.uuid.uuidString)
    stateLock.lock()
    writeInProgress.remove(key)
    let writeResult = writeResults.removeValue(forKey: key)
    stateLock.unlock()
    Log.d("Write completed for \(key), error: \(error?.localizedDescription ?? "none")")

    if let result = writeResult {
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
    let key = requestKey(deviceId: deviceId, serviceUuid: characteristic.service?.uuid.uuidString ?? "", characteristicUuid: characteristic.uuid.uuidString)
    Log.d("Notification state updated for \(key), error: \(error?.localizedDescription ?? "none")")

    stateLock.lock()
    let notifyResult = notifyResults.removeValue(forKey: key)
    stateLock.unlock()
    if let result = notifyResult {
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
