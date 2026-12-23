import CoreBluetooth

/// CoreBluetooth link to the thermometer base. Two kinds are understood:
///
/// - Temprobe BBQB1 (protocol in `Temprobe`): scan for FFE0, service FFF0, notify FFF1,
///   FFF3, FFF5, sync target and unit on FFF4 (this starts the temperature stream).
/// - AiLink probe case (protocol in `AiLink`): also advertises FFE0, recognised by its
///   manufacturer data. Service FFE0, notify FFE2 and FFE3, handshake on FFE3, then a
///   status about twice a second. It has no alarm the app can set.
///
/// What kind a base is, and the AiLink case's scramble key, is learned from its advert
/// and remembered per base, so a pending connect works without a fresh scan.
/// iPhone keeps that pending `connect` open, so a base that is switched off or out of
/// range (or an AiLink case with its probe back in) is picked up again by itself.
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

    /// Kind of the base in the current session.
    private var kind: BaseKind = .temprobe
    private let directory = KnownBases()

    private var wanted: BaseAlarmSetting?
    private struct Out { var characteristic: String; var bytes: [UInt8] }
    private var queue: [Out] = []
    private var writing = false
    private var writeToken = 0
    private var lastTargetFrame: [UInt8]?
    private var lastBatteryQuery = Date.distantPast
    private var framesSinceLog = 0

    // AiLink session
    private var assemblers: [String: AiLink.Assembler] = [:]
    private var challenge: [UInt8] = []
    private var lastEmit = Date.distantPast
    private var lastFood: Double?
    private var lastBatteries: Batteries?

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
        if ready, kind == .temprobe { enqueueSync() }
    }

    func stopBeep() {
        guard ready, kind == .temprobe else { return }
        enqueue([Out(characteristic: Temprobe.command, bytes: Temprobe.clearAlarm)])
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
                // Both kinds advertise FFE0.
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
        // Unknown to this iPhone (e.g. after reinstall), or a case whose key we lack:
        // find it by scanning.
        let known = directory[id]
        guard let p = peripheral, known?.kind != .ailink || known?.mac != nil else {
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
        assemblers = [:]
        challenge = []
        lastEmit = .distantPast
        lastFood = nil
        lastBatteries = nil
    }

    nonisolated static func displayName(_ id: UUID) -> String {
        "Base \(id.uuidString.prefix(4).uppercased())"
    }

    // MARK: Writing (one command at a time)

    private func enqueueSync() {
        guard let w = wanted else { return }
        let frames = Temprobe.sync(targetC: w.targetC, fahrenheitDisplay: w.unit == .fahrenheit)
        lastTargetFrame = frames.first { $0[0] == 0x22 && $0[1] == Temprobe.internalChannel }
        lastBatteryQuery = Date()
        enqueue(frames.map { Out(characteristic: Temprobe.command, bytes: $0) })
    }

    private func enqueue(_ items: [Out]) {
        queue += items
        pump()
    }

    private func pump() {
        guard !writing, ready, let next = queue.first, let p = peripheral else { return }
        queue.removeFirst()
        guard let c = characteristics[next.characteristic] else {
            pump()
            return
        }
        // Temprobe: with response when offered. AiLink: without, as its own app does.
        let withResponse = kind == .temprobe
            ? c.properties.contains(.write)
            : !c.properties.contains(.writeWithoutResponse)
        log.add("→ \(next.characteristic) \(Temprobe.hex(next.bytes))")
        p.writeValue(Data(next.bytes), for: c, type: withResponse ? .withResponse : .withoutResponse)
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

    // MARK: Session setup per kind

    private var serviceUUID: String { kind == .temprobe ? Temprobe.service : AiLink.service }

    private var wantedCharacteristics: [String] {
        kind == .temprobe
            ? [Temprobe.status, Temprobe.legacy, Temprobe.command, Temprobe.temperatures]
            : [AiLink.write, AiLink.notify, AiLink.writeAndNotify]
    }

    private var requiredCharacteristics: [String] {
        kind == .temprobe ? [Temprobe.status, Temprobe.command, Temprobe.temperatures] : wantedCharacteristics
    }

    /// In this order. Temprobe: the same order as its original app.
    private var notifyCharacteristics: [String] {
        kind == .temprobe ? [Temprobe.status, Temprobe.legacy, Temprobe.temperatures] : [AiLink.notify, AiLink.writeAndNotify]
    }

    private func optional(_ key: String) -> Bool { kind == .temprobe && key == Temprobe.legacy }

    private func sessionReady() {
        ready = true
        if kind == .ailink {
            // The case says nothing until the handshake; then it streams by itself.
            challenge = (0..<16).map { _ in UInt8.random(in: 0...255) }
            enqueue([AiLink.handshake(0x23, challenge), AiLink.versionQuery, AiLink.syncTime()]
                .map { Out(characteristic: AiLink.writeAndNotify, bytes: $0) })
        }
        setPhase(.connected) // Temprobe: the store answers with `send`, which starts the stream.
    }

    // MARK: Incoming data

    private func handle(_ uuid: String, _ bytes: [UInt8]) {
        if kind == .ailink {
            var a = assemblers[uuid] ?? AiLink.Assembler()
            let frames = a.add(bytes)
            assemblers[uuid] = a
            frames.forEach { handleAiLink(uuid, $0) }
            return
        }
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
                enqueue([Out(characteristic: Temprobe.command, bytes: Temprobe.batteryQuery)])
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

    private func handleAiLink(_ uuid: String, _ frame: [UInt8]) {
        guard let id = peripheral?.identifier, let key = directory[id], let mac = key.mac, let cid = key.cid else { return }
        switch AiLink.decode(frame, cid: cid, mac: mac) {
        case .challenge(let c):
            log.add("← \(uuid) håndtryk fra basen")
            enqueue([Out(characteristic: AiLink.writeAndNotify, bytes: AiLink.handshake(0x24, AiLink.tea16(c)))])
        case .answer(let a):
            log.add("← \(uuid) håndtryk \(a == AiLink.tea16(challenge) ? "ok" : "afviger")")
        case .status(let s):
            let probe = s.probes.first
            let food = probe?.foodC
            let now = Date()
            // About two a second, often the same: pass changes at once, the rest once a second.
            if food != lastFood || now.timeIntervalSince(lastEmit) >= 0.95 {
                framesSinceLog += 1
                if framesSinceLog >= 15 || framesSinceLog == 1 || food != lastFood {
                    log.add("← \(uuid) \(Temprobe.hex(frame))  mad \(food.map { "\($0)" } ?? "–")")
                    if framesSinceLog >= 15 { framesSinceLog = 1 }
                }
                lastEmit = now
                lastFood = food
                onEvent?(.reading(Reading(time: now, internalC: food ?? 0, ambientC: probe?.ambientC),
                                  valid: food != nil))
            }
            let b = Batteries(probe: probe?.battery, base: s.caseBattery)
            if b != lastBatteries {
                lastBatteries = b
                log.add("Batteri: base \(s.caseBattery) %\(s.caseCharging ? " (lader)" : ""), sonde \(probe.map { "\($0.battery) %" } ?? "–")")
                onEvent?(.batteries(b))
            }
        case .timeRequest:
            log.add("← \(uuid) basen beder om tiden")
            enqueue([Out(characteristic: AiLink.writeAndNotify, bytes: AiLink.syncTime())])
        case .version(let v):
            log.add("← \(uuid) version \(v)")
            onEvent?(.firmware(v))
        case .other:
            log.add("← \(uuid) \(Temprobe.hex(frame))")
        case .invalid:
            log.add("← \(uuid) ugyldig \(Temprobe.hex(frame))")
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
            kind = directory[restored.identifier]?.kind ?? .temprobe
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = advertisedName ?? peripheral.name ?? ""
        let maker = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data).map { [UInt8]($0) }
        let rssi = RSSI.doubleValue
        MainActor.assumeIsolated {
            // FFE0 is common on cheap Bluetooth modules: only Temprobe bases (BBQB…) and
            // AiLink cases (by their manufacturer data) count.
            let foundKind: BaseKind
            if name.uppercased().hasPrefix("BBQB") {
                foundKind = .temprobe
                if directory[id] == nil { directory[id] = .init(kind: .temprobe) }
            } else if let ad = maker.flatMap(AiLink.advert) {
                foundKind = .ailink
                let entry = KnownBases.Entry(kind: .ailink, mac: ad.mac, cid: ad.cid)
                if directory[id] != entry { directory[id] = entry }
            } else {
                return
            }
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
                                       strength: previous * 0.7 + strength * 0.3, kind: foundKind)
            if isNew { log.add("Fandt \(name) \(Self.displayName(id)) (\(foundKind.rawValue)) \(Int(rssi)) dBm") }
            onEvent?(.discovered(Array(found.values)))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            resetSession()
            kind = directory[peripheral.identifier]?.kind ?? .temprobe
            log.add("Forbundet (\(kind.rawValue)). Finder tjenester")
            setPhase(.connecting)
            peripheral.delegate = self
            peripheral.discoverServices([Self.uuid(serviceUUID)])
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
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.uuid(serviceUUID) }) else {
                log.add("Tjenesten \(serviceUUID) mangler")
                setPhase(.incompatible)
                return
            }
            peripheral.discoverCharacteristics(wantedCharacteristics.map(Self.uuid), for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] { characteristics[c.uuid.uuidString.uppercased()] = c }
            let required = requiredCharacteristics
            guard required.allSatisfy({ characteristics[$0] != nil }) else {
                log.add("Mangler kanaler: \(required.filter { characteristics[$0] == nil })")
                setPhase(.incompatible)
                return
            }
            for key in notifyCharacteristics {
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
            if !ok, !optional(key) {
                setPhase(.incompatible)
                return
            }
            guard awaitingNotify.isEmpty, !ready else { return }
            sessionReady()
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

/// What kind each base is, and an AiLink case's scramble key, by iPhone's id for it.
/// Learned from adverts and kept, so a pending connect needs no fresh scan.
final class KnownBases {
    struct Entry: Codable, Equatable {
        var kind: BaseKind
        var mac: [UInt8]? = nil
        var cid: [UInt8]? = nil
    }

    private let key = "kendte-baser"
    private var entries: [String: Entry]

    init() {
        let data = UserDefaults.standard.data(forKey: key)
        entries = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    subscript(id: UUID) -> Entry? {
        get { entries[id.uuidString] }
        set {
            entries[id.uuidString] = newValue
            if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
        }
    }
}
