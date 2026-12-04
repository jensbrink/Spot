import Foundation
import Observation

// MARK: - Platform services the store talks to

enum NotificationPermission: Equatable { case notDetermined, allowed, denied }

/// Sound and vibration on the phone while an alarm rings.
@MainActor
protocol PhoneAlarm: AnyObject {
    var isRinging: Bool { get }
    func startRinging()
    func stopRinging()
}

@MainActor
protocol Notifying: AnyObject {
    func currentPermission(_ done: @escaping (NotificationPermission) -> Void)
    func requestPermission(_ done: @escaping (NotificationPermission) -> Void)
    /// Posts the alarm. With sound it repeats every 30 s until cancelled.
    func postAlarm(title: String, withSound: Bool)
    func cancelAlarm()
    func postInfo(id: String, title: String, body: String)
}

// MARK: - Screen state

/// The states of the main screen (description section 3).
enum ScreenPhase: Equatable {
    case searching, connecting, live, frozen, stale, bluetoothOff, noPermission
}

enum AlarmPhase: Equatable { case idle, ringing, stopped }

enum SetupStep: Equatable {
    case intro, denied, bluetoothOff, searching, connecting, failed, done
}

struct Pill: Equatable {
    var text: String
    var warning = false
    var id = UUID()
}

enum Timing {
    static let freezeAfter: TimeInterval = 5
    static let greyAfter: TimeInterval = 20
    static let forgetAfter: TimeInterval = 600
    static let searchText1: TimeInterval = 3
    static let searchText2: TimeInterval = 15
    static let pill: TimeInterval = 2.6
}

@Observable
@MainActor
final class ThermoStore {
    @ObservationIgnored let link: BaseLink
    @ObservationIgnored let phone: PhoneAlarm
    @ObservationIgnored let notifier: Notifying
    @ObservationIgnored private let defaults: UserDefaults

    // Saved between launches
    private(set) var savedBase: SavedBase?
    private(set) var target: Double?
    private(set) var phoneSound = true
    private(set) var baseSound = true
    private(set) var shortcuts = Shortcut.defaults
    var unit: TempUnit = .celsius { didSet { persist(); if !restoring { syncBase() } } }
    var keepAwake = true { didSet { persist() } }
    var lowBatteryLimit = 20 { didSet { persist(); checkBatteries() } }

    // Live
    private(set) var bluetooth: BluetoothAvailability = .unknown
    private(set) var linkPhase: LinkPhase = .idle
    private(set) var latest: Reading?
    /// The latest value came from before the app was restarted.
    private(set) var latestIsFromEarlier = false
    private(set) var batteries = Batteries()
    private(set) var firmware: String?
    private(set) var targetAcknowledged = false
    private(set) var history: History
    private(set) var alarm: AlarmPhase = .idle
    private(set) var pill: Pill?
    private(set) var notificationPermission: NotificationPermission = .notDetermined
    private(set) var dragging = false
    /// Demo: a simulated base instead of the real one.
    private(set) var demoMode = false
    @ObservationIgnored var demoSwitcher: ((Bool) -> Void)?
    @ObservationIgnored private var lastSent: BaseAlarmSetting?

    // Derived each tick
    private(set) var phase: ScreenPhase = .searching
    /// 0: no text, 1: "Søger efter basen", 2: "Søger stadig…"
    private(set) var searchStage = 0
    /// Connected, but no usable value for a while.
    private(set) var waitingForValidReading = false

    // First start
    private(set) var inSetup = false
    private(set) var setupStep: SetupStep = .intro
    private(set) var discovered: [DiscoveredBase] = []
    private(set) var selectedBaseID: String?
    private(set) var failedBaseIDs: Set<String> = []
    @ObservationIgnored private var userPickedBase = false
    @ObservationIgnored private var discovering = false
    @ObservationIgnored private var setupConnectStarted = Date.distantPast

    @ObservationIgnored private(set) var appActive = true
    @ObservationIgnored private var phaseSince = Date()
    @ObservationIgnored private var connectedSince: Date?
    @ObservationIgnored private var pillTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastHistorySave = Date()
    @ObservationIgnored private var batteryWarned: Set<String> = []
    /// Breathing playback rate goal (1 = 3.4 s), read by the form every frame.
    @ObservationIgnored private(set) var breathRate: Double = 1

    init(link: BaseLink, phone: PhoneAlarm, notifier: Notifying,
         defaults: UserDefaults = .standard, history: History? = nil) {
        self.link = link
        self.phone = phone
        self.notifier = notifier
        self.defaults = defaults
        self.history = history ?? HistoryStore.load()
        restore()
        if let last = self.history.last, Date().timeIntervalSince(last.time) < Timing.forgetAfter {
            latest = last
            latestIsFromEarlier = true
        }
        link.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// Call once when the app starts.
    func start() {
        if savedBase == nil {
            beginSetup()
        } else {
            // Even without a recorded permission, activating shows the dialog or the denied state.
            link.activate()
        }
        updatePhase(now: Date())
        refreshNotificationPermission()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    var route: Route { savedBase == nil || inSetup ? .setup : .main }
    enum Route { case setup, main }

    // MARK: - Derived values for the screens

    /// Target reached: red form, white number and ring.
    var targetReached: Bool {
        guard let t = target, let r = latest, phase == .live || phase == .frozen else { return false }
        return reached(r.internalC, t)
    }

    /// The target counts as reached when the number on screen shows it.
    /// (The base gets the target in whole °F and may beep a few tenths earlier.)
    func reached(_ c: Double, _ t: Double) -> Bool {
        unit.display(c).rounded() >= unit.display(t).rounded()
    }

    /// After "Stop lyd", the alarm re-arms once the meat is this far below the target,
    /// so small wobbles around the target don't start it again.
    static let rearmMargin = 1.0

    var showsValue: Bool { [.live, .frozen, .stale].contains(phase) }

    var ambientText: String {
        if (phase == .live || phase == .frozen), let a = latest?.ambientC {
            return "Ambient \(unit.label(a))"
        }
        return "Ambient –"
    }

    var selectedShortcutIndex: Int? {
        guard let t = target else { return nil }
        return shortcuts.firstIndex { abs($0.celsius - t) < 0.01 }
    }

    /// The base icon is dimmed until the base confirms the target.
    var baseSettingPending: Bool { baseSound && target != nil && !targetAcknowledged }

    var lowBatteryText: String? {
        let probeLow = batteries.probe.map { $0 <= lowBatteryLimit } ?? false
        let baseLow = batteries.base.map { $0 <= lowBatteryLimit } ?? false
        guard linkPhase == .connected else { return nil }
        switch (probeLow, baseLow) {
        case (true, true): return "Lavt batteri i sonde og base"
        case (true, false): return "Sonde: Lavt · \(batteries.probe ?? 0) %"
        case (false, true): return "Base: Lavt · \(batteries.base ?? 0) %"
        default: return nil
        }
    }

    func summary(_ c: Double) -> String {
        let t = unit.label(c)
        switch (phoneSound, baseSound) {
        case (true, true): return "Telefon og base bipper ved \(t)"
        case (true, false): return "Telefonen bipper ved \(t)"
        case (false, true): return "Basen bipper ved \(t)"
        case (false, false): return "Ingen lyd ved \(t)"
        }
    }

    var alarmTitle: String { "Målet på \(unit.label(target ?? 0)) er nået" }

    var alarmSubtitle: String {
        switch (phoneSound, baseSound) {
        case (true, true): return "Telefon og base bipper"
        case (true, false): return "Telefonen bipper"
        case (false, true): return "Basen bipper"
        case (false, false): return "Lyden er slået fra"
        }
    }

    // MARK: - Target

    func tapShortcut(_ i: Int) {
        guard shortcuts.indices.contains(i) else { return }
        if selectedShortcutIndex == i {
            setTarget(nil)
        } else {
            setTarget(shortcuts[i].celsius)
            showPill(summary(shortcuts[i].celsius))
            warnIfNotificationsOff()
        }
    }

    /// Called continuously while the user drags the ring.
    func dragTarget(to c: Double) {
        let v = min(100, max(0, unit.snap(c)))
        if !dragging {
            dragging = true
            if alarm == .ringing { silencePhoneAndNotifications() }
            alarm = .idle
        }
        if target != v { target = v }
    }

    func endDrag() {
        guard dragging else { return }
        dragging = false
        alarm = .idle
        persist()
        syncBase()
        if let t = target {
            showPill(summary(t))
            warnIfNotificationsOff()
        }
        evaluateAlarm()
    }

    func setTarget(_ c: Double?) {
        if alarm == .ringing { silencePhoneAndNotifications() }
        alarm = .idle
        target = c.map { min(100, max(0, $0)) }
        persist()
        syncBase()
        evaluateAlarm()
    }

    func togglePhoneSound() {
        phoneSound.toggle()
        persist()
        if !phoneSound, phone.isRinging { phone.stopRinging() }
        if phoneSound, alarm == .ringing, appActive { phone.startRinging() }
        guard let t = target else { return }
        showPill(phoneSound ? "Telefonen bipper ved \(unit.label(t))" : "Telefonen er lydløs")
        if phoneSound { warnIfNotificationsOff() }
    }

    func toggleBaseSound() {
        baseSound.toggle()
        persist()
        if !baseSound, alarm == .ringing { link.stopBeep() }
        syncBase()
        guard let t = target else { return }
        showPill(baseSound ? "Basen bipper ved \(unit.label(t))" : "Basen bipper ikke")
    }

    func saveShortcut(_ i: Int, name: String, celsius: Double) {
        guard shortcuts.indices.contains(i) else { return }
        let wasTarget = selectedShortcutIndex == i
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        shortcuts[i].name = trimmed.isEmpty ? shortcuts[i].name : String(trimmed.prefix(14))
        shortcuts[i].celsius = min(100, max(0, celsius))
        persist()
        if wasTarget { setTarget(shortcuts[i].celsius) }
    }

    func resetShortcuts() {
        shortcuts = Shortcut.defaults
        persist()
    }

    // MARK: - Alarm

    private func evaluateAlarm() {
        guard let t = target, !dragging, let r = latest, phase == .live || phase == .frozen,
              !latestIsFromEarlier else { return }
        if reached(r.internalC, t) {
            if alarm == .idle { ring() }
        } else if r.internalC < t - Self.rearmMargin, alarm == .stopped {
            // Clearly below the target again: re-arm, and give the base its target back.
            alarm = .idle
            syncBase()
        }
        // A ringing alarm keeps ringing until it is stopped.
    }

    private func ring() {
        alarm = .ringing
        if phoneSound { phone.startRinging() }
        if !appActive {
            notifier.postAlarm(title: alarmTitle, withSound: phoneSound && !phone.isRinging)
        }
    }

    /// "Stop lyd": stops phone and base.
    func stopAlarm() {
        guard alarm == .ringing else { return }
        alarm = .stopped
        silencePhoneAndNotifications()
        link.stopBeep()
        // The base repeats its alarm every few minutes while above the target.
        // Take the target off the base until the alarm is re-armed.
        syncBase()
    }

    private func silencePhoneAndNotifications() {
        phone.stopRinging()
        notifier.cancelAlarm()
    }

    // MARK: - App lifecycle

    func setActive(_ active: Bool) {
        appActive = active
        if active {
            notifier.cancelAlarm()
            if alarm == .ringing, phoneSound, !phone.isRinging { phone.startRinging() }
            refreshNotificationPermission()
            tick()
        } else {
            if alarm == .ringing {
                notifier.postAlarm(title: alarmTitle, withSound: phoneSound && !phone.isRinging)
            }
            HistoryStore.save(history)
        }
    }

    func refreshNotificationPermission() {
        notifier.currentPermission { [weak self] p in self?.notificationPermission = p }
    }

    func requestNotificationPermission() {
        notifier.requestPermission { [weak self] p in self?.notificationPermission = p }
    }

    /// When a target is set and the phone is meant to beep, make sure it can.
    private func warnIfNotificationsOff() {
        guard phoneSound else { return }
        switch notificationPermission {
        case .notDetermined:
            requestNotificationPermission()
        case .denied:
            showPill("Notifikationer er slået fra. Telefonen kan ikke give besked", warning: true, duration: 4)
        case .allowed:
            break
        }
    }

    func showPill(_ text: String, warning: Bool = false, duration: TimeInterval = Timing.pill) {
        pill = Pill(text: text, warning: warning)
        pillTask?.cancel()
        pillTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.pill = nil
        }
    }

    // MARK: - Base events

    private func handle(_ event: BaseEvent) {
        switch event {
        case .availability(let a):
            bluetooth = a
            if inSetup { setupAvailabilityChanged() }
            else if a == .poweredOn, let base = savedBase { link.connect(to: base.id) }
            updatePhase(now: Date())

        case .discovered(let list):
            guard inSetup, setupStep == .searching else { return }
            var merged = discovered
            for b in list {
                if let i = merged.firstIndex(where: { $0.id == b.id }) { merged[i] = b } else { merged.append(b) }
            }
            discovered = merged
            if !userPickedBase {
                selectedBaseID = merged.filter { !failedBaseIDs.contains($0.id) }
                    .max { $0.strength < $1.strength }?.id ?? merged.first?.id
            }

        case .phase(let p):
            let wasConnected = linkPhase == .connected
            linkPhase = p
            if p == .connected {
                connectedSince = Date()
                if !wasConnected { syncBase(force: true) }
            } else {
                connectedSince = nil
                targetAcknowledged = false
            }
            if inSetup, setupStep == .connecting, p == .incompatible, let id = selectedBaseID {
                failedBaseIDs.insert(id)
                setupStep = .failed
            }
            updatePhase(now: Date())

        case .reading(let r, let valid):
            guard valid else { return }
            latest = r
            latestIsFromEarlier = false
            history.append(r)
            breathRate = Breath.playbackRate(risePerMinute: history.risePerMinute(now: r.time))
            updatePhase(now: Date())
            if inSetup, setupStep == .connecting { finishSetupSoon() }
            evaluateAlarm()

        case .batteries(let b):
            batteries = b
            checkBatteries()

        case .firmware(let f):
            firmware = f

        case .targetAcknowledged:
            targetAcknowledged = true

        case .buttonPressed:
            if alarm == .ringing {
                stopAlarm()
            } else if alarm == .idle, baseSound, let t = target, let r = latest, r.internalC >= t - Self.rearmMargin {
                // The base beeped first (whole °F target) and was stopped on the base itself.
                alarm = .stopped
                syncBase()
            }
            // Otherwise it is the echo of our own stop command.
        }
    }

    /// What the base should hold right now.
    var wantedBaseSetting: BaseAlarmSetting {
        BaseAlarmSetting(targetC: baseSound && alarm != .stopped ? target : nil, unit: unit)
    }

    /// Sends the wanted setting when it changed, or always after a (re)connect,
    /// because target sync is what starts the base's temperature stream.
    private func syncBase(force: Bool = false) {
        let s = wantedBaseSetting
        guard force || s != lastSent else { return }
        lastSent = s
        targetAcknowledged = false
        link.send(s)
    }

    private func checkBatteries() {
        for (key, level, name) in [("probe", batteries.probe, "sonden"), ("base", batteries.base, "basen")] {
            guard let level else { continue }
            if level <= lowBatteryLimit {
                if !batteryWarned.contains(key) {
                    batteryWarned.insert(key)
                    notifier.postInfo(id: "battery-\(key)", title: "Lavt batteri i \(name)",
                                      body: "Der er \(level) % tilbage.")
                }
            } else if level > lowBatteryLimit + 5 {
                // Readings wobble a few percent; only re-arm the warning well above the limit.
                batteryWarned.remove(key)
            }
        }
    }

    // MARK: - Clock

    private func tick() {
        let now = Date()
        updatePhase(now: now)
        if now.timeIntervalSince(lastHistorySave) > 30 {
            lastHistorySave = now
            HistoryStore.save(history)
        }
    }

    func computePhase(now: Date) -> ScreenPhase {
        switch bluetooth {
        case .poweredOff: return .bluetoothOff
        case .unauthorized, .unsupported: return .noPermission
        default: break
        }
        if linkPhase == .connecting { return .connecting }
        if let r = latest {
            let age = now.timeIntervalSince(r.time)
            if latestIsFromEarlier {
                if age < Timing.forgetAfter { return .stale }
            } else if age < Timing.freezeAfter && linkPhase == .connected {
                return .live
            } else if age < Timing.greyAfter {
                return .frozen
            } else if age < Timing.forgetAfter {
                return .stale
            }
        }
        // Connected without a usable value looks like connecting.
        if linkPhase == .connected { return .connecting }
        return .searching
    }

    private func updatePhase(now: Date) {
        let p = computePhase(now: now)
        if p != phase {
            phase = p
            phaseSince = now
        }
        let inSearch = now.timeIntervalSince(phaseSince)
        let stage = phase != .searching ? 0
            : inSearch >= Timing.searchText2 ? 2
            : inSearch >= Timing.searchText1 ? 1 : 0
        if stage != searchStage { searchStage = stage }
        let waiting = phase == .connecting && linkPhase == .connected
            && (connectedSince.map { now.timeIntervalSince($0) > 5 } ?? false)
        if waiting != waitingForValidReading { waitingForValidReading = waiting }
    }

    // MARK: - First start

    func beginSetup() {
        inSetup = true
        discovered = []
        failedBaseIDs = []
        selectedBaseID = nil
        discovering = false
        if link.hasBluetoothPermission {
            // Skip the explanation: show the search rings while Bluetooth reports in.
            setupStep = .searching
            link.activate()
            setupAvailabilityChanged()
        } else {
            setupStep = .intro
        }
    }

    /// "Fortsæt" on the intro: shows iPhone's own permission dialog.
    func continueFromIntro() {
        link.activate()
        setupAvailabilityChanged()
    }

    private func setupAvailabilityChanged() {
        switch bluetooth {
        case .unauthorized, .unsupported:
            setupStep = .denied
        case .poweredOff:
            if setupStep != .done { setupStep = .bluetoothOff }
        case .poweredOn:
            if [.intro, .denied, .bluetoothOff].contains(setupStep)
                || (setupStep == .searching && !discovering) { startSearch() }
        case .unknown:
            break // Waiting for the user to answer the dialog.
        }
    }

    func startSearch() {
        setupStep = .searching
        userPickedBase = false
        discovering = true
        link.startDiscovery()
    }

    func chooseBase(_ id: String) {
        selectedBaseID = id
        userPickedBase = true
    }

    func useSelectedBase() {
        guard let id = selectedBaseID else { return }
        link.stopDiscovery()
        discovering = false
        setupStep = .connecting
        setupConnectStarted = Date()
        latest = nil
        link.connect(to: id)
    }

    private func finishSetupSoon() {
        // Let the dot finish gliding into the middle before the form grows.
        let wait = max(0, 1.2 - Date().timeIntervalSince(setupConnectStarted))
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, self.setupStep == .connecting,
                  let id = self.selectedBaseID,
                  let base = self.discovered.first(where: { $0.id == id }) else { return }
            self.savedBase = SavedBase(id: base.id, name: base.name)
            self.persist()
            self.setupStep = .done
        }
    }

    /// "Vælg en anden"
    func chooseAnother() {
        link.disconnect()
        userPickedBase = false
        selectedBaseID = discovered.first { !failedBaseIDs.contains($0.id) }?.id
        setupStep = .searching
        discovering = true
        link.startDiscovery()
    }

    /// "Gå til termometeret"
    func finishSetup() {
        inSetup = false
        updatePhase(now: Date())
    }

    /// "Glem base"
    func forgetBase() {
        link.disconnect()
        if alarm == .ringing { silencePhoneAndNotifications() }
        alarm = .idle
        savedBase = nil
        inSetup = false
        target = nil
        latest = nil
        batteries = Batteries()
        firmware = nil
        linkPhase = .idle
        lastSent = nil
        persist()
    }

    /// Settings → "Demo uden base". Forgets the base; first start follows.
    func setDemoMode(_ on: Bool) {
        guard on != demoMode else { return }
        forgetBase()
        history = History()
        HistoryStore.save(history)
        demoMode = on
        persist()
        demoSwitcher?(on)
    }

    // MARK: - Persistence

    private struct Saved: Codable {
        var base: SavedBase?
        var target: Double?
        var phoneSound: Bool
        var baseSound: Bool
        var shortcuts: [Shortcut]
        var unit: TempUnit
        var keepAwake: Bool
        var lowBatteryLimit: Int
        var demo: Bool?
    }

    @ObservationIgnored private var restoring = false

    private func persist() {
        guard !restoring else { return }
        let s = Saved(base: savedBase, target: target, phoneSound: phoneSound, baseSound: baseSound,
                      shortcuts: shortcuts, unit: unit, keepAwake: keepAwake, lowBatteryLimit: lowBatteryLimit,
                      demo: demoMode)
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: "indstillinger") }
    }

    private func restore() {
        guard let data = defaults.data(forKey: "indstillinger"),
              let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        restoring = true
        savedBase = s.base
        target = s.target
        phoneSound = s.phoneSound
        baseSound = s.baseSound
        shortcuts = s.shortcuts
        unit = s.unit
        keepAwake = s.keepAwake
        lowBatteryLimit = s.lowBatteryLimit
        demoMode = s.demo ?? false
        // A demo base saved by an earlier version: real bases have UUID ids.
        if !demoMode, let b = savedBase, UUID(uuidString: b.id) == nil {
            savedBase = nil
            history = History()
            HistoryStore.save(history)
        }
        restoring = false
    }
}
