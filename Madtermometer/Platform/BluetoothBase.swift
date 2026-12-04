import CoreBluetooth

/// CoreBluetooth link to the Temprobe BBQB1 base (protocol in `Temprobe`).
///
/// Flow: scan for FFE0 → connect → service FFF0 → notify FFF1, FFF3, FFF5 →
/// sync target and unit on FFF4 (this starts the temperature stream) →
/// temperatures on FFF5 about every 2 s, battery asked for about every 10 s.
/// iPhone keeps a pending `connect` open to a known base, so a base that is
/// switched off or out of range is picked up again by itself.
@MainActor
final class BluetoothBase: NSObject, BaseLink, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onEvent: (@MainActor (BaseEvent) -> Void)?
    var isSimulated: Bool { false }
    var hasBluetoothPermission: Bool { CBManager.authorization == .allowedAlways }

    private let log = DiagnosticsLog.shared
    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var targetID: UUID?
    private var listing = false
    private var searchingForTarget = false
    private var found: [UUID: DiscoveredBase] = [:]
    private var characteristics: [String: CBCharacteristic] = [:]
    private var awaitingNotify: Set<String> = []
    private var ready = false
    private var phase: LinkPhase = .idle

    private var wanted: BaseAlarmSetting?
    private var queue: [[UInt8]] = []
    private var writing = false
    private var writeToken = 0
    private var lastTargetFrame: [UInt8]?
    private var lastBatteryQuery = Date.distantPast
    private var framesSinceLog = 0

    nonisolated private static func uuid(_ short: String) -> CBUUID { CBUUID(string: short) }

    // MARK: BaseLink

    func activate() {
        if let manager {
            onEvent?(.availability(BluetoothAccess.map(manager.state)))
            return
        }
        log.add("Bluetooth startes")
        manager = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "madtermometer.central",
        ])
    }

    func startDiscovery() {
        listing = true
        found = [:]
        updateScan()
    }

    func stopDiscovery() {
        listing = false
        updateScan()
    }

    func connect(to id: String) {
        guard let uuid = UUID(uuidString: id) else {
            log.add("Ugyldigt base-id \(id)")
            return
        }
        if let p = peripheral, p.identifier != uuid { drop(p) }
        targetID = uuid
        if ready, peripheral?.identifier == uuid {
            setPhase(.connected, force: true)
            return
        }
        setPhase(.searching, force: true)
        reconnect()
    }

    func disconnect() {
        targetID = nil
        if let p = peripheral { drop(p) }
        searchingForTarget = false
        updateScan()
        setPhase(.idle, force: true)
    }

    func send(_ setting: BaseAlarmSetting) {
        wanted = setting
        if ready { enqueueSync() }
    }

    func stopBeep() {
        guard ready else { return }
        enqueue([Temprobe.clearAlarm])
    }

    // MARK: Connection helpers

    private func setPhase(_ p: LinkPhase, force: Bool = false) {
        guard force || p != phase else { return }
        if p != phase { log.add("Forbindelse: \(p)") }
        phase = p
        onEvent?(.phase(p))
    }

    private func updateScan() {
        guard let m = manager, m.state == .poweredOn else { return }
        if listing || searchingForTarget {
            if !m.isScanning {
                m.scanForPeripherals(withServices: [Self.uuid(Temprobe.advertisedService)],
                                     options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
                log.add("Scanner efter \(Temprobe.advertisedService)")
            }
        } else if m.isScanning {
            m.stopScan()
        }
    }

    private func reconnect() {
        guard let m = manager, m.state == .poweredOn, let id = targetID else { return }
        if peripheral == nil { peripheral = m.retrievePeripherals(withIdentifiers: [id]).first }
        guard let p = peripheral else {
            // Unknown to this iPhone (e.g. after reinstall): find it by scanning.
            searchingForTarget = true
            updateScan()
            return
        }
        p.delegate = self
        if p.state == .disconnected {
            log.add("Forbinder til \(Self.displayName(p.identifier))")
            m.connect(p)
        }
    }

    private func drop(_ p: CBPeripheral) {
        manager?.cancelPeripheralConnection(p)
        peripheral = nil
        resetSession()
    }

    private func resetSession() {
        ready = false
        characteristics = [:]
        awaitingNotify = []
        queue = []
        writing = false
        lastTargetFrame = nil
    }

    nonisolated static func displayName(_ id: UUID) -> String {
        "Base \(id.uuidString.prefix(4).uppercased())"
    }

    // MARK: Writing (one command at a time, with response)

    private func enqueueSync() {
        guard let w = wanted else { return }
        let frames = Temprobe.sync(targetC: w.targetC, fahrenheitDisplay: w.unit == .fahrenheit)
        lastTargetFrame = frames.first { $0[0] == 0x22 && $0[1] == Temprobe.internalChannel }
        lastBatteryQuery = Date()
        enqueue(frames)
    }

    private func enqueue(_ frames: [[UInt8]]) {
        queue += frames
        pump()
    }

    private func pump() {
        guard !writing, ready, !queue.isEmpty, let p = peripheral,
              let c = characteristics[Temprobe.command] else { return }
        let frame = queue.removeFirst()
        let withResponse = c.properties.contains(.write)
        log.add("→ FFF4 \(Temprobe.hex(frame))")
        p.writeValue(Data(frame), for: c, type: withResponse ? .withResponse : .withoutResponse)
        writing = true
        writeToken += 1
        let token = writeToken
        let wait: UInt64 = withResponse ? 1_500_000_000 : 60_000_000
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard let self, self.writing, self.writeToken == token else { return }
            if withResponse { self.log.add("Intet skrivesvar; fortsætter") }
            self.writing = false
            self.pump()
        }
    }

    // MARK: Incoming data

    private func handle(_ uuid: String, _ bytes: [UInt8]) {
        let frame = Temprobe.decode(characteristic: uuid, bytes)
        switch frame {
        case .placeholder:
            log.add("← \(uuid) startværdi (ignoreres)")
        case let .temperatures(internalC, ambientC):
            framesSinceLog += 1
            if framesSinceLog >= 15 || framesSinceLog == 1 {
                log.add("← FFF5 \(Temprobe.hex(bytes))  intern \(internalC.map { "\($0)" } ?? "–")  ambient \(ambientC.map { "\($0)" } ?? "–")")
                if framesSinceLog >= 15 { framesSinceLog = 1 }
            }
            onEvent?(.reading(Reading(time: Date(), internalC: internalC ?? 0, ambientC: ambientC),
                              valid: internalC != nil))
            if Date().timeIntervalSince(lastBatteryQuery) > 10 {
                lastBatteryQuery = Date()
                enqueue([Temprobe.batteryQuery])
            }
        case let .battery(base, probe):
            log.add("← FFF1 batteri: base \(base) %, sonde \(probe) %")
            // 0 on the probe slot happens when the probe is missing: treat as unknown.
            onEvent?(.batteries(Batteries(probe: probe == 0 ? nil : min(100, probe), base: min(100, base))))
        case let .echo(opcode, echoed):
            log.add("← FFF1 svar \(Temprobe.hex(echoed))")
            if opcode == 0x22, echoed == lastTargetFrame { onEvent?(.targetAcknowledged) }
        case .alarmCleared:
            log.add("← FFF1 alarm stoppet")
            onEvent?(.buttonPressed)
        case .unknown:
            log.add("← \(uuid) ukendt \(Temprobe.hex(bytes))")
        }
    }

    // MARK: CBCentralManagerDelegate (delivered on the main queue)

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            let a = BluetoothAccess.map(state)
            log.add("Bluetooth: \(a)")
            onEvent?(.availability(a))
            if state == .poweredOn {
                updateScan()
                reconnect()
            } else {
                resetSession()
                if targetID != nil { setPhase(.searching) }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
        MainActor.assumeIsolated {
            guard let restored else { return }
            log.add("Gendanner forbindelse efter iOS genstart af appen")
            peripheral = restored
            restored.delegate = self
            targetID = restored.identifier
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = advertisedName ?? peripheral.name ?? ""
        let rssi = RSSI.doubleValue
        MainActor.assumeIsolated {
            // FFE0 is common on cheap Bluetooth modules; only bases named BBQB… count.
            guard name.uppercased().hasPrefix("BBQB") else { return }
            if searchingForTarget, id == targetID {
                searchingForTarget = false
                self.peripheral = peripheral
                updateScan()
                reconnect()
            }
            guard listing, rssi < 0 else { return }
            let strength = min(1, max(0, (rssi + 95) / 55))
            let previous = found[id]?.strength ?? strength
            let isNew = found[id] == nil
            found[id] = DiscoveredBase(id: id.uuidString, name: Self.displayName(id),
                                       strength: previous * 0.7 + strength * 0.3)
            if isNew { log.add("Fandt \(name) \(Self.displayName(id)) \(Int(rssi)) dBm") }
            onEvent?(.discovered(Array(found.values)))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            log.add("Forbundet. Finder tjenester")
            resetSession()
            setPhase(.connecting)
            peripheral.delegate = self
            peripheral.discoverServices([Self.uuid(Temprobe.service)])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        let reason = error?.localizedDescription ?? "ingen fejl"
        MainActor.assumeIsolated {
            log.add("Afbrudt (\(reason))")
            resetSession()
            guard targetID == peripheral.identifier else { return }
            setPhase(.searching)
            central.connect(peripheral) // Waits until the base is back.
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        let reason = error?.localizedDescription ?? "ukendt"
        MainActor.assumeIsolated {
            log.add("Kunne ikke forbinde (\(reason))")
            guard targetID == peripheral.identifier else { return }
            central.connect(peripheral)
        }
    }

    // MARK: CBPeripheralDelegate

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.uuid(Temprobe.service) }) else {
                log.add("Tjenesten \(Temprobe.service) mangler")
                setPhase(.incompatible)
                return
            }
            peripheral.discoverCharacteristics(
                [Temprobe.status, Temprobe.legacy, Temprobe.command, Temprobe.temperatures].map(Self.uuid),
                for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] { characteristics[c.uuid.uuidString.uppercased()] = c }
            let required = [Temprobe.status, Temprobe.command, Temprobe.temperatures]
            guard required.allSatisfy({ characteristics[$0] != nil }) else {
                log.add("Mangler kanaler: \(required.filter { characteristics[$0] == nil })")
                setPhase(.incompatible)
                return
            }
            // Same order as the original app: FFF1, FFF3, FFF5.
            for key in [Temprobe.status, Temprobe.legacy, Temprobe.temperatures] {
                guard let c = characteristics[key] else { continue }
                awaitingNotify.insert(key)
                peripheral.setNotifyValue(true, for: c)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        let key = characteristic.uuid.uuidString.uppercased()
        let ok = error == nil && characteristic.isNotifying
        MainActor.assumeIsolated {
            log.add("Abonnement \(key): \(ok ? "ok" : "fejl")")
            awaitingNotify.remove(key)
            if !ok, key != Temprobe.legacy {
                setPhase(.incompatible)
                return
            }
            guard awaitingNotify.isEmpty, !ready else { return }
            ready = true
            setPhase(.connected) // The store answers with `send`, which starts the stream.
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        let key = characteristic.uuid.uuidString.uppercased()
        let bytes = [UInt8](characteristic.value ?? Data())
        MainActor.assumeIsolated { handle(key, bytes) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        let reason = error?.localizedDescription
        MainActor.assumeIsolated {
            if let reason { log.add("Skrivefejl: \(reason)") }
            writing = false
            pump()
        }
    }
}
