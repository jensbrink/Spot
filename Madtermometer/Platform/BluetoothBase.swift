import CoreBluetooth

/// The base's Bluetooth protocol. NOT KNOWN YET.
/// Fill in the UUIDs and the four functions from the base's documentation.
/// As soon as `isConfigured` is true, the app uses `BluetoothBase` instead of the simulator.
enum BaseProtocol {
    /// The service the base advertises. Scanning filters on it.
    static let service: CBUUID? = nil
    /// Notifies measurements (internal, ambient, validity) about every 2 s.
    static let measurement: CBUUID? = nil
    /// Target / alarm setting. Written with response; the response is the base's receipt.
    static let alarmSetting: CBUUID? = nil
    /// Notifies when the button on the base is pressed (optional).
    static let button: CBUUID? = nil
    /// Battery levels of probe and base (optional).
    static let batteries: CBUUID? = nil
    /// Standard Device Information: firmware revision string.
    static let firmware = CBUUID(string: "2A26")
    static let deviceInformation = CBUUID(string: "180A")

    static var isConfigured: Bool { service != nil && measurement != nil }

    static func parseMeasurement(_ data: Data, at time: Date) -> (reading: Reading, valid: Bool)? { nil }
    static func parseBatteries(_ data: Data) -> Batteries? { nil }
    static func encode(_ setting: BaseAlarmSetting) -> Data? { nil }
    static func stopBeepCommand() -> Data? { nil }
}

/// CoreBluetooth transport for the real base.
/// iPhone keeps a pending `connect` open to a known base, so no retry timer is needed.
@MainActor
final class BluetoothBase: NSObject, BaseLink, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onEvent: (@MainActor (BaseEvent) -> Void)?
    var isSimulated: Bool { false }
    var hasBluetoothPermission: Bool { CBManager.authorization == .allowedAlways }

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var targetID: UUID?
    private var scanning = false
    private var found: [UUID: DiscoveredBase] = [:]
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var pendingSetting: BaseAlarmSetting?

    func activate() {
        guard manager == nil else { return }
        manager = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "madtermometer.central",
        ])
    }

    func startDiscovery() {
        scanning = true
        found = [:]
        scanIfPossible()
    }

    func stopDiscovery() {
        scanning = false
        manager?.stopScan()
    }

    func connect(to id: String) {
        targetID = UUID(uuidString: id)
        onEvent?(.phase(.searching))
        reconnect()
    }

    func disconnect() {
        targetID = nil
        if let p = peripheral { manager?.cancelPeripheralConnection(p) }
        peripheral = nil
        characteristics = [:]
        onEvent?(.phase(.idle))
    }

    func send(_ setting: BaseAlarmSetting) {
        pendingSetting = setting
        writePendingSetting()
    }

    func stopBeep() {
        guard let p = peripheral, let uuid = BaseProtocol.alarmSetting,
              let c = characteristics[uuid], let data = BaseProtocol.stopBeepCommand() else { return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    // MARK: Helpers

    private func scanIfPossible() {
        guard scanning, let m = manager, m.state == .poweredOn, let service = BaseProtocol.service else { return }
        m.scanForPeripherals(withServices: [service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func reconnect() {
        guard let m = manager, m.state == .poweredOn, let id = targetID else { return }
        let p = peripheral ?? m.retrievePeripherals(withIdentifiers: [id]).first
        guard let p else {
            // Unknown to iPhone: scan for it.
            scanning = true
            scanIfPossible()
            return
        }
        peripheral = p
        p.delegate = self
        if p.state == .disconnected { m.connect(p) }
    }

    private func writePendingSetting() {
        guard let setting = pendingSetting, let p = peripheral, let uuid = BaseProtocol.alarmSetting,
              let c = characteristics[uuid], let data = BaseProtocol.encode(setting) else { return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    // MARK: CBCentralManagerDelegate (delivered on the main queue)

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            onEvent?(.availability(BluetoothAccess.map(state)))
            if state == .poweredOn {
                scanIfPossible()
                reconnect()
            } else if targetID != nil {
                onEvent?(.phase(.searching))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
        MainActor.assumeIsolated {
            guard let restored else { return }
            peripheral = restored
            restored.delegate = self
            targetID = restored.identifier
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "Base \(id.uuidString.prefix(4))"
        let strength = min(1, max(0, (RSSI.doubleValue + 95) / 55))
        MainActor.assumeIsolated {
            if let target = targetID, target == id, self.peripheral == nil {
                self.peripheral = peripheral
                peripheral.delegate = self
                central.stopScan()
                central.connect(peripheral)
                return
            }
            guard scanning else { return }
            found[id] = DiscoveredBase(id: id.uuidString, name: name, strength: strength)
            onEvent?(.discovered(Array(found.values)))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            onEvent?(.phase(.connecting))
            var services = [BaseProtocol.deviceInformation]
            if let s = BaseProtocol.service { services.append(s) }
            peripheral.discoverServices(services)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated {
            characteristics = [:]
            guard targetID != nil else { return }
            onEvent?(.phase(.searching))
            central.connect(peripheral) // Pending until the base is back.
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated {
            guard targetID != nil else { return }
            central.connect(peripheral)
        }
    }

    // MARK: CBPeripheralDelegate

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let services = peripheral.services,
                  services.contains(where: { $0.uuid == BaseProtocol.service }) else {
                onEvent?(.phase(.incompatible))
                return
            }
            for s in services { peripheral.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] {
                characteristics[c.uuid] = c
                if c.uuid == BaseProtocol.firmware { peripheral.readValue(for: c) }
                if [BaseProtocol.measurement, BaseProtocol.button, BaseProtocol.batteries].contains(c.uuid) {
                    peripheral.setNotifyValue(true, for: c)
                }
            }
            guard service.uuid == BaseProtocol.service else { return }
            if let m = BaseProtocol.measurement, characteristics[m] != nil {
                onEvent?(.phase(.connected))
                writePendingSetting() // Re-send the wanted setting on every reconnect.
            } else {
                onEvent?(.phase(.incompatible))
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        let uuid = characteristic.uuid
        let data = characteristic.value ?? Data()
        let now = Date()
        MainActor.assumeIsolated {
            if uuid == BaseProtocol.measurement, let m = BaseProtocol.parseMeasurement(data, at: now) {
                onEvent?(.reading(m.reading, valid: m.valid))
            } else if uuid == BaseProtocol.batteries, let b = BaseProtocol.parseBatteries(data) {
                onEvent?(.batteries(b))
            } else if uuid == BaseProtocol.button {
                onEvent?(.buttonPressed)
            } else if uuid == BaseProtocol.firmware, let s = String(data: data, encoding: .utf8) {
                onEvent?(.firmware(s))
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        let ok = error == nil && characteristic.uuid == BaseProtocol.alarmSetting
        MainActor.assumeIsolated {
            if ok { onEvent?(.targetAcknowledged) }
        }
    }
}
