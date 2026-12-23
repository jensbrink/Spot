import Foundation
import Observation

/// A pretend base, used until the real Bluetooth protocol is known.
/// Bluetooth on/off and permission are real (from `BluetoothAccess`);
/// bases, measurements, batteries and the base button are simulated.
/// Settings has a "Simulering" section that drives it.
@Observable
@MainActor
final class SimulatedBase: BaseLink {
    @ObservationIgnored var onEvent: (@MainActor (BaseEvent) -> Void)?
    @ObservationIgnored var permissionProvider: @MainActor () -> Bool = { false }
    /// Creates the real Bluetooth manager (shows iPhone's dialog).
    @ObservationIgnored var activator: (@MainActor () -> Void)?

    var isSimulated: Bool { true }
    var hasBluetoothPermission: Bool { permissionProvider() }

    // Knobs for the simulation panel
    var isPoweredOn = true
    var isStreaming = true
    var temperature: Double = 21
    /// Rise in °C per minute.
    var rise: Double = 0
    var ambient: Double = 121
    var probeBattery: Double = 82
    private(set) var isBeeping = false
    private(set) var note = ""

    struct Fake { let id: String; let strength: Double; let appearsAfter: Double; let broken: Bool; var kind = BaseKind.temprobe }
    @ObservationIgnored let fakes = [
        Fake(id: "4F2A", strength: 0.9, appearsAfter: 1.3, broken: false),
        Fake(id: "91C0", strength: 0.55, appearsAfter: 2.6, broken: true),
        // Behaves like an AiLink case: the app sets no alarm on it.
        Fake(id: "07BE", strength: 0.2, appearsAfter: 3.8, broken: false, kind: .ailink),
    ]

    @ObservationIgnored private var availability: BluetoothAvailability = .unknown
    @ObservationIgnored private var linkTarget: String?
    @ObservationIgnored private var phase: LinkPhase = .idle
    @ObservationIgnored private var phaseSince = Date()
    @ObservationIgnored private var searchDelay: TimeInterval = 0.6
    @ObservationIgnored private var nextReading: Date?
    @ObservationIgnored private var discoveryStarted: Date?
    @ObservationIgnored private var announced = 0
    @ObservationIgnored private var ackAt: Date?
    @ObservationIgnored private var targetC: Double?
    @ObservationIgnored private var poweredOffAt: Date?
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var dropping = false
    @ObservationIgnored private var riseAfterDrop: (at: Date, rate: Double)?
    @ObservationIgnored private var lastBatteries: Int?
    @ObservationIgnored private var timer: Timer?

    init() {
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: BaseLink

    func activate() {
        activator?()
        // Re-announce, e.g. after switching to demo mode.
        if availability != .unknown { onEvent?(.availability(availability)) }
    }

    /// Called by `BluetoothAccess` with the real Bluetooth state.
    func setAvailability(_ a: BluetoothAvailability) {
        guard a != availability else { return }
        availability = a
        onEvent?(.availability(a))
        if a != .poweredOn, linkTarget != nil { setPhase(.searching) }
    }

    func startDiscovery() {
        discoveryStarted = Date()
        announced = 0
    }

    func stopDiscovery() { discoveryStarted = nil }

    func connect(to id: String) {
        linkTarget = id
        searchDelay = 0.6
        setPhase(.searching)
    }

    func disconnect() {
        linkTarget = nil
        nextReading = nil
        setPhase(.idle)
    }

    func send(_ setting: BaseAlarmSetting) {
        targetC = setting.targetC
        if targetC == nil { isBeeping = false }
        ackAt = Date().addingTimeInterval(0.4)
    }

    func stopBeep() { isBeeping = false }

    // MARK: Panel actions

    /// "Typisk start": found at once, first reading at room temperature,
    /// probe goes into the meat and falls to about 6°, then rises in the oven.
    func playTypicalStart() {
        guard let id = linkTarget else { return }
        temperature = 21
        rise = 0
        ambient = 21
        isStreaming = true
        isPoweredOn = true
        dropping = false
        riseAfterDrop = nil
        note = "Søger efter basen"
        connect(to: id)
        searchDelay = 1.2
        after(6.5) { [weak self] in
            guard let self else { return }
            self.note = "Sonden stikkes i kødet"
            self.dropping = true
        }
    }

    /// "Lang søgning": the base answers after 18 seconds.
    func playLongSearch() {
        guard let id = linkTarget else { return }
        note = "Søger i 18 sekunder"
        connect(to: id)
        searchDelay = 18
    }

    func pressButton() {
        isBeeping = false
        onEvent?(.buttonPressed)
    }

    func batteriesChanged() {
        if phase == .connected { sendBatteries() }
    }

    // MARK: Simulation

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            work()
        }
    }

    private func setPhase(_ p: LinkPhase) {
        guard p != phase else { return }
        phase = p
        phaseSince = Date()
        onEvent?(.phase(p))
    }

    private func sendBatteries() {
        onEvent?(.batteries(Batteries(probe: Int(probeBattery.rounded()), base: 64)))
    }

    private func tick() {
        let now = Date()
        let dt = min(1, now.timeIntervalSince(lastTick ?? now))
        lastTick = now
        evolveTemperature(now: now, dt: dt)

        guard availability == .poweredOn else { return }

        if let started = discoveryStarted, isPoweredOn {
            let visible = fakes.filter { now.timeIntervalSince(started) >= $0.appearsAfter }
            if visible.count != announced {
                announced = visible.count
                onEvent?(.discovered(visible.map {
                    DiscoveredBase(id: $0.id, name: "Base \($0.id)", strength: $0.strength, kind: $0.kind)
                }))
            }
        }

        guard let id = linkTarget else { return }
        let elapsed = now.timeIntervalSince(phaseSince)

        if isPoweredOn { poweredOffAt = nil } else if poweredOffAt == nil { poweredOffAt = now }

        switch phase {
        case .idle, .searching:
            if isPoweredOn && elapsed >= searchDelay {
                setPhase(.connecting)
                if !note.isEmpty { note = "Basen er fundet" }
            }
        case .connecting:
            if !isPoweredOn {
                setPhase(.searching)
            } else if elapsed >= 0.9 {
                if fakes.first(where: { $0.id == id })?.broken == true {
                    setPhase(.incompatible)
                } else {
                    setPhase(.connected)
                    nextReading = now.addingTimeInterval(1)
                    sendBatteries()
                    onEvent?(.firmware("2.3"))
                }
            }
        case .connected:
            if let off = poweredOffAt {
                // The phone notices a lost base after a couple of seconds.
                if now.timeIntervalSince(off) >= 2 {
                    nextReading = nil
                    searchDelay = 0.6
                    setPhase(.searching)
                }
            } else if isStreaming, let next = nextReading, now >= next {
                nextReading = next.addingTimeInterval(2)
                if now.timeIntervalSince(next) > 4 { nextReading = now.addingTimeInterval(2) }
                emitReading(now: now)
            }
            if let at = ackAt, now >= at {
                ackAt = nil
                onEvent?(.targetAcknowledged)
            }
        case .incompatible:
            break
        }
    }

    private func emitReading(now: Date) {
        let r = Reading(time: now, internalC: temperature, ambientC: ambient)
        if let t = targetC {
            if temperature >= t {
                if !isBeeping && !beepDone { isBeeping = true; beepDone = true }
            } else {
                beepDone = false
                isBeeping = false
            }
        }
        onEvent?(.reading(r, valid: true))
        if note == "Basen er fundet" { note = "Første måling: \(Int(temperature.rounded()))°" }
    }

    @ObservationIgnored private var beepDone = false

    private func evolveTemperature(now: Date, dt: Double) {
        if dropping {
            temperature += (6 - temperature) * (1 - exp(-dt / 2.5))
            if temperature < 6.3 {
                temperature = 6
                dropping = false
                note = "Kødet er 6°"
                riseAfterDrop = (now.addingTimeInterval(3), 6)
            }
        } else if let r = riseAfterDrop, now >= r.at {
            riseAfterDrop = nil
            rise = r.rate
            ambient = 121
            note = "I ovnen. Stiger 6° pr. minut, så du kan se alarmen"
        } else if rise != 0 {
            temperature = min(100, max(0, temperature + rise / 60 * dt))
        }
    }
}
