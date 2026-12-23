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
    /// An ordinary notification, now or after a delay. Same id replaces.
    /// `offerEndCook` adds an "Afslut måling" button that works from the lock screen.
    func postInfo(id: String, title: String, body: String, after: TimeInterval, offerEndCook: Bool)
    func cancelInfo(id: String)
}

// MARK: - Screen state

/// The states of the main screen.
enum ScreenPhase: Equatable {
    case searching, connecting, live, stale, bluetoothOff, noPermission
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
    /// No reading for this long: grey and still.
    static let staleAfter: TimeInterval = 5
    /// Then a line about who can still give an alarm, and (in the background) a notification:
    /// this is not a short drop.
    static let noticeAfter: TimeInterval = 20
    /// Then the waiting screen. The target stays cached.
    static let forgetAfter: TimeInterval = 15 * 60
    /// A cook is over after this long without data: target and history start fresh.
    static let cookLifetime: TimeInterval = History.keep
    /// Connected but the probe sends nothing usable (e.g. in its charger).
    static let probeSilentAfter: TimeInterval = 8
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
    @ObservationIgnored private let storage: Storage

    /// Everything saved. Written to disk on every change, except mid-drag.
    private(set) var state: SavedState {
        didSet { if !dragging { storage.save(state) } }
    }
    /// History of the active base.
    private(set) var history: History

    // Live
    private(set) var bluetooth: BluetoothAvailability = .unknown
    private(set) var linkPhase: LinkPhase = .idle
    private(set) var latest: Reading?
    private(set) var batteries = Batteries()
    private(set) var firmware: String?
    private(set) var targetAcknowledged = false
    private(set) var alarm: AlarmPhase = .idle
    private(set) var pill: Pill?
    private(set) var notificationPermission: NotificationPermission = .notDetermined
    private(set) var dragging = false
    /// Counts refused target changes, so the screen can give a haptic "no".
    private(set) var refusals = 0

    // Derived each tick
    private(set) var phase: ScreenPhase = .searching
    /// 0: no text, 1: "Søger efter basen", 2: "Søger stadig…"
    private(set) var searchStage = 0
    /// Connected, but no usable value for a while.
    private(set) var probeSilent = false
    /// One line about the situation: probe silent, or who can still alarm.
    private(set) var notice: String?
    /// A reading in the last 15 minutes: the main screen is shown.
    private(set) var hasRecentData = false

    // First start
    private(set) var inSetup = false
    private(set) var setupStep: SetupStep = .intro
    private(set) var discovered: [DiscoveredBase] = []
    private(set) var selectedBaseID: String?
    private(set) var failedBaseIDs: Set<String> = []
    @ObservationIgnored private var userPickedBase = false
    @ObservationIgnored private var discovering = false
    @ObservationIgnored private var setupConnectStarted = Date.distantPast

    @ObservationIgnored var demoSwitcher: ((Bool) -> Void)?
    @ObservationIgnored private(set) var appActive = true
    @ObservationIgnored private var phaseSince = Date()
    @ObservationIgnored private var connectedSince: Date?
    /// When usable data last arrived (or the app started without any).
    @ObservationIgnored private var dataSince = Date()
    /// `latest` came from the base in this session, not from saved history.
    @ObservationIgnored private var latestFromLink = false
    @ObservationIgnored private var lastSent: BaseAlarmSetting?
    /// "Stop lyd" was pressed without contact; the base gets it on reconnect.
    @ObservationIgnored private var baseStopPending = false
    @ObservationIgnored private var pillTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastHistorySave = Date()
    @ObservationIgnored private var batteryWarned: Set<String> = []
    /// The app is keeping (or trying to keep) a connection to the saved base.
    @ObservationIgnored private var holdingBase = false
    /// Why data stopped, as far as the app knows; picks the notification's text.
    @ObservationIgnored private var silence: Silence = .unknown
    private enum Silence { case unknown, baseGone, probeSilent }
    /// Breathing playback rate goal (1 = 3.4 s), read by the form every frame.
    @ObservationIgnored private(set) var breathRate: Double = 1

    private static let silenceID = "forbindelse"

    init(link: BaseLink, phone: PhoneAlarm, notifier: Notifying, storage: Storage = .standard) {
        self.link = link
        self.phone = phone
        self.notifier = notifier
        self.storage = storage
        let s = storage.loadState()
        state = s
        history = s.activeBaseID.map(storage.loadHistory) ?? History()
        restoreRecentReading()
        expireOldCook(now: Date())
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
        refresh()
        refreshNotificationPermission()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Three modes: first use (no base), the main screen (data in the last 15 min,
    /// or an alarm that hasn't been stopped), and the waiting screen (everything else).
    var route: Route {
        if savedBase == nil || inSetup { return .setup }
        if alarm == .ringing { return .main }
        return hasRecentData && !cookEnded ? .main : .waiting
    }
    enum Route { case setup, main, waiting }

    // MARK: - Saved values

    private var activeRecord: BaseRecord? { state.activeBaseID.flatMap { state.bases[$0] } }

    var savedBase: SavedBase? {
        guard let id = state.activeBaseID, let r = state.bases[id] else { return nil }
        return SavedBase(id: id, name: r.name)
    }

    var target: Double? { activeRecord?.target }
    /// The cook was ended with "Afslut måling" and no new one has started.
    var cookEnded: Bool { activeRecord?.cookEnded == true }
    var baseKind: BaseKind { activeRecord?.kind ?? .temprobe }
    /// Whether the base can beep at a target the app sets.
    var baseHasAlarm: Bool { baseKind.hasBaseAlarm }
    var baseSound: Bool { baseHasAlarm && (activeRecord?.baseSound ?? true) }
    var phoneSound: Bool { state.phoneSound }
    var shortcuts: [Shortcut] { state.shortcuts }
    var demoMode: Bool { state.demo }

    var unit: TempUnit {
        get { state.unit }
        set { state.unit = newValue; syncBase() }
    }

    var keepAwake: Bool {
        get { state.keepAwake }
        set { state.keepAwake = newValue }
    }

    var lowBatteryLimit: Int {
        get { state.lowBatteryLimit }
        set { state.lowBatteryLimit = newValue; checkBatteries() }
    }

    var chartWindow: TimeInterval {
        get { state.chartWindow }
        set { state.chartWindow = newValue }
    }

    private func updateActiveRecord(_ change: (inout BaseRecord) -> Void) {
        guard let id = state.activeBaseID, var r = state.bases[id] else { return }
        change(&r)
        state.bases[id] = r
    }

    // MARK: - Derived values for the screens

    /// Target reached: red form, white number and ring.
    var targetReached: Bool {
        guard let t = target, let r = latest, phase == .live else { return false }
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

    var showsValue: Bool { phase == .live || phase == .stale }

    var ambientText: String {
        if phase == .live, let a = latest?.ambientC { return "Ambient \(unit.label(a))" }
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

    /// The target only changes with contact, so the base always holds what the app shows.
    var canChangeTarget: Bool { savedBase != nil && linkPhase == .connected }

    func refuseTargetChange() {
        refusals += 1
        showPill("Målet kan ikke ændres uden forbindelse til basen")
    }

    /// The shortcut that is the current target can't be edited without contact.
    func canEditShortcut(_ i: Int) -> Bool { selectedShortcutIndex != i || canChangeTarget }

    func tapShortcut(_ i: Int) {
        guard shortcuts.indices.contains(i) else { return }
        if selectedShortcutIndex == i {
            setTarget(nil)
        } else if setTarget(shortcuts[i].celsius) {
            showPill(summary(shortcuts[i].celsius))
            warnIfNotificationsOff()
        }
    }

    /// Start of a deliberate drag on the ring. Returns false (and says why) without contact.
    func beginTargetDrag() -> Bool {
        guard canChangeTarget else {
            refuseTargetChange()
            return false
        }
        if alarm == .ringing { silencePhoneAndNotifications() }
        alarm = .idle
        dragging = true
        return true
    }

    /// Called continuously while the user drags the ring.
    func dragTarget(to c: Double) {
        guard dragging else { return }
        let v = min(100, max(0, unit.snap(c)))
        if target != v { updateActiveRecord { $0.target = v; $0.lastUsed = Date() } }
    }

    func endDrag() {
        guard dragging else { return }
        dragging = false
        alarm = .idle
        storage.save(state)
        syncBase()
        if let t = target {
            showPill(summary(t))
            warnIfNotificationsOff()
        }
        evaluateAlarm()
    }

    @discardableResult
    func setTarget(_ c: Double?) -> Bool {
        guard canChangeTarget else {
            refuseTargetChange()
            return false
        }
        if alarm == .ringing { silencePhoneAndNotifications() }
        alarm = .idle
        updateActiveRecord {
            $0.target = c.map { min(100, max(0, $0)) }
            $0.lastUsed = Date()
        }
        syncBase()
        evaluateAlarm()
        return true
    }

    func togglePhoneSound() {
        state.phoneSound.toggle()
        if !phoneSound, phone.isRinging { phone.stopRinging() }
        if phoneSound, alarm == .ringing, appActive { phone.startRinging() }
        guard let t = target else { return }
        showPill(phoneSound ? "Telefonen bipper ved \(unit.label(t))" : "Telefonen er lydløs")
        if phoneSound { warnIfNotificationsOff() }
    }

    func toggleBaseSound() {
        guard baseHasAlarm else { return }
        // Changes what the base holds, so it needs contact while a target is set.
        guard canChangeTarget || target == nil else {
            refuseTargetChange()
            return
        }
        updateActiveRecord { $0.baseSound.toggle() }
        if !baseSound, alarm == .ringing { link.stopBeep() }
        syncBase()
        guard let t = target else { return }
        showPill(baseSound ? "Basen bipper ved \(unit.label(t))" : "Basen bipper ikke")
    }

    func saveShortcut(_ i: Int, name: String, celsius: Double) {
        guard shortcuts.indices.contains(i) else { return }
        let wasTarget = selectedShortcutIndex == i
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        var s = state.shortcuts[i]
        if !trimmed.isEmpty { s.name = String(trimmed.prefix(14)) }
        s.celsius = min(100, max(0, celsius))
        state.shortcuts[i] = s
        if wasTarget { setTarget(s.celsius) }
    }

    func resetShortcuts() {
        state.shortcuts = Shortcut.defaults
    }

    // MARK: - Alarm

    private func evaluateAlarm() {
        guard let t = target, !dragging, let r = latest, phase == .live else { return }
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
        DiagnosticsLog.shared.add("Alarm: målet er nået (\(appActive ? "appen er åben" : "i baggrunden"))")
        if phoneSound { phone.startRinging() }
        if !appActive {
            notifier.postAlarm(title: alarmTitle, withSound: phoneSound && !phone.isRinging)
        }
    }

    /// "Stop lyd": stops phone and base.
    func stopAlarm() {
        guard alarm == .ringing else { return }
        alarm = .stopped
        DiagnosticsLog.shared.add("Alarm stoppet\(linkPhase == .connected ? "" : " uden forbindelse")")
        silencePhoneAndNotifications()
        if linkPhase == .connected {
            link.stopBeep()
        } else {
            baseStopPending = baseSound
        }
        // The base repeats its alarm every few minutes while above the target.
        // Take the target off the base until the alarm is re-armed.
        syncBase()
        refresh()
    }

    private func silencePhoneAndNotifications() {
        phone.stopRinging()
        notifier.cancelAlarm()
    }

    // MARK: - App lifecycle

    func setActive(_ active: Bool) {
        appActive = active
        DiagnosticsLog.shared.add(active ? "Appen er åben" : "Appen er i baggrunden")
        if active {
            notifier.cancelAlarm()
            notifier.cancelInfo(id: Self.silenceID)
            if alarm == .ringing, phoneSound, !phone.isRinging { phone.startRinging() }
            refreshNotificationPermission()
            tick()
        } else {
            if alarm == .ringing {
                notifier.postAlarm(title: alarmTitle, withSound: phoneSound && !phone.isRinging)
            }
            silence = linkPhase != .connected ? .baseGone : probeSilent ? .probeSilent : .unknown
            armSilenceNotification()
            saveHistory()
            applyConnectionPolicy()
        }
    }

    // MARK: - Holding the base

    /// A cook is going on: a target is set, or data arrived in the last 15 minutes,
    /// and it hasn't been ended. A target keeps it going until "Afslut måling" or
    /// six hours without data, so a long cook is never dropped.
    var cookActive: Bool {
        savedBase != nil && !cookEnded && (target != nil || hasRecentData)
    }

    /// The base may only take one phone at a time, so the app holds it only while it's
    /// open or a cook is going on. Otherwise it lets go, so another phone can use it.
    private var shouldHoldBase: Bool {
        savedBase != nil && !inSetup && (appActive || cookActive)
    }

    private func applyConnectionPolicy() {
        guard let base = savedBase, !inSetup else { return }
        if shouldHoldBase, !holdingBase {
            holdingBase = true
            DiagnosticsLog.shared.add("Holder basen")
            if bluetooth == .poweredOn { link.connect(to: base.id) } else { link.activate() }
        } else if !shouldHoldBase, holdingBase {
            holdingBase = false
            DiagnosticsLog.shared.add("Frigiver basen (ingen måling i gang)")
            link.disconnect()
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
            else if a == .poweredOn, shouldHoldBase, let base = savedBase {
                holdingBase = true
                link.connect(to: base.id)
            }
            refresh()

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
                expireOldCook(now: Date())
                connectedSince = Date()
                if !wasConnected {
                    syncBase(force: true)
                    if baseStopPending {
                        link.stopBeep()
                        baseStopPending = false
                    }
                }
            } else {
                connectedSince = nil
                targetAcknowledged = false
                if wasConnected, p == .searching {
                    silence = .baseGone
                    armSilenceNotification()
                }
            }
            if inSetup, setupStep == .connecting, p == .incompatible, let id = selectedBaseID {
                failedBaseIDs.insert(id)
                setupStep = .failed
            }
            refresh()

        case .reading(let r, let valid):
            guard valid else {
                // The base is there but the probe measures nothing (e.g. in its charger).
                if silence != .probeSilent {
                    silence = .probeSilent
                    armSilenceNotification()
                }
                refresh()
                return
            }
            if cookEnded {
                // A new cook after "Afslut måling": fresh graph.
                DiagnosticsLog.shared.add("Ny måling startet")
                history = History()
                updateActiveRecord { $0.cookEnded = nil }
            }
            silence = .unknown
            latest = r
            latestFromLink = true
            dataSince = Date()
            history.append(r)
            breathRate = Breath.playbackRate(risePerMinute: history.risePerMinute(now: r.time))
            refresh()
            if inSetup, setupStep == .connecting { finishSetupSoon() }
            evaluateAlarm()
            armSilenceNotification()

        case .batteries(let b):
            batteries = b
            checkBatteries()

        case .firmware(let f):
            firmware = f

        case .targetAcknowledged:
            targetAcknowledged = true

        case .buttonPressed:
            baseStopPending = false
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

    /// "Who can still alarm" in one sentence, for the screen and the notification.
    private var outageText: String {
        if baseStopPending { return "Basen bipper måske stadig" }
        if let t = wantedBaseSetting.targetC { return "Basen bipper ved \(unit.label(t)), hvis den er tændt" }
        return "Telefonen kan ikke give besked uden forbindelse"
    }

    /// The "this is not a short drop" notification, 20 s after the last valid reading.
    /// While the app is in the background it is re-armed with every reading, so it fires
    /// however the data stops, even if iOS never tells the app. Its text follows what the
    /// app has learned (base gone, probe silent). Only while a target is set.
    private func armSilenceNotification() {
        guard !appActive, target != nil, savedBase != nil, !cookEnded else {
            notifier.cancelInfo(id: Self.silenceID)
            return
        }
        let after = Timing.noticeAfter - Date().timeIntervalSince(dataSince)
        guard after > 0.5 else { return } // That moment has passed.
        let title: String, body: String
        switch silence {
        case .probeSilent:
            title = "Sonden sender ingen måling"
            body = "Er målingen færdig?"
        case .baseGone:
            title = "Forbindelsen til basen er tabt"
            body = (baseKind.offWhenProbeDocked ? "Ligger sonden i basen? " : "") + outageText + "."
        case .unknown:
            title = "Ingen nye målinger"
            body = outageText + "."
        }
        if silence != .unknown { DiagnosticsLog.shared.add("Besked om \(Int(after)) s: \(title)") }
        notifier.postInfo(id: Self.silenceID, title: title, body: body, after: after, offerEndCook: true)
    }

    // MARK: - Ending a cook

    /// "Afslut måling": the cook is done. The target goes (the base is told now, or at the
    /// next connect) and the waiting screen follows. The finished curve stays viewable;
    /// the next cook's first reading starts a fresh graph. Nothing old comes back.
    func endCook() {
        DiagnosticsLog.shared.add("Måling afsluttet\(linkPhase == .connected ? "" : " uden forbindelse")")
        if alarm == .ringing {
            silencePhoneAndNotifications()
            if linkPhase == .connected { link.stopBeep() } else { baseStopPending = baseSound }
        }
        alarm = .idle
        updateActiveRecord {
            $0.target = nil
            $0.cookEnded = true
            $0.lastUsed = Date()
        }
        syncBase()
        notifier.cancelInfo(id: Self.silenceID)
        saveHistory()
        refresh()
    }

    private func checkBatteries() {
        for (key, level, name) in [("probe", batteries.probe, "sonden"), ("base", batteries.base, "basen")] {
            guard let level else { continue }
            if level <= lowBatteryLimit {
                if !batteryWarned.contains(key) {
                    batteryWarned.insert(key)
                    notifier.postInfo(id: "battery-\(key)", title: "Lavt batteri i \(name)",
                                      body: "Der er \(level) % tilbage.", after: 0, offerEndCook: false)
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
        refresh(at: now)
        if now.timeIntervalSince(lastHistorySave) > 30 {
            lastHistorySave = now
            saveHistory()
        }
    }

    private func saveHistory() {
        guard let id = state.activeBaseID else { return }
        storage.saveHistory(history, id)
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
            if age < Timing.staleAfter, latestFromLink, linkPhase == .connected { return .live }
            if age < Timing.forgetAfter { return .stale }
        }
        // Connected without a usable value looks like connecting.
        return linkPhase == .connected ? .connecting : .searching
    }

    /// Recomputes phase, search text and notice. Runs on every tick and event.
    func refresh(at now: Date = Date()) {
        expireOldCook(now: now)
        let recent = latest.map { now.timeIntervalSince($0.time) < Timing.forgetAfter } ?? false
        if recent != hasRecentData { hasRecentData = recent }
        let p = computePhase(now: now)
        if p != phase {
            phase = p
            phaseSince = now
        }
        let inPhase = now.timeIntervalSince(phaseSince)
        let stage = phase != .searching ? 0
            : inPhase >= Timing.searchText2 ? 2
            : inPhase >= Timing.searchText1 ? 1 : 0
        if stage != searchStage { searchStage = stage }

        let quiet = now.timeIntervalSince(max(dataSince, connectedSince ?? .distantPast))
        let silent = linkPhase == .connected && phase != .live && quiet >= Timing.probeSilentAfter
        if silent != probeSilent { probeSilent = silent }

        var text: String?
        if silent {
            text = "Ingen måling fra sonden. Tag den ud af laderen."
        } else if target != nil, linkPhase != .connected,
                  [.stale, .searching, .bluetoothOff].contains(phase),
                  now.timeIntervalSince(dataSince) >= Timing.noticeAfter {
            text = outageText
        }
        if text != notice { notice = text }
        if shouldHoldBase != holdingBase { applyConnectionPolicy() }
    }

    /// After six hours without data the cook is over: the cached target is dropped
    /// (the base gets "no target" on the next connect) and old readings go.
    private func expireOldCook(now: Date) {
        // The newer of the last reading and when the target was last set.
        let lastSeen = [history.last?.time, activeRecord?.lastUsed].compactMap { $0 }.max()
        if target != nil, let seen = lastSeen, now.timeIntervalSince(seen) > Timing.cookLifetime {
            DiagnosticsLog.shared.add("Målet er udløbet efter 6 timer uden data")
            updateActiveRecord { $0.target = nil }
            if alarm != .ringing { alarm = .idle }
            if linkPhase == .connected { syncBase() }
        }
        if let first = history.points.first, now.timeIntervalSince(first.time) > History.keep {
            history.trim(now: now)
        }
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
        history = History()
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
            self.activate(base)
            self.setupStep = .done
        }
    }

    /// Makes a base the active one. A base the app already knows gets its
    /// target, base sound and history back, so a cook continues where it was.
    private func activate(_ base: DiscoveredBase) {
        var record = state.bases[base.id] ?? BaseRecord(name: base.name)
        record.lastUsed = Date()
        record.kind = base.kind == .temprobe ? nil : base.kind
        // Setup already brought readings: an ended cook gives way to a fresh one.
        let freshCook = record.cookEnded == true
        record.cookEnded = nil
        var s = state
        s.bases[base.id] = record
        s.activeBaseID = base.id
        state = s
        var merged = freshCook ? History() : storage.loadHistory(base.id)
        for r in history.points { merged.append(r) }
        history = merged
        saveHistory()
        holdingBase = true
        syncBase(force: true)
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
        refresh()
    }

    /// "Glem base": forgets this base and only its data.
    func forgetBase() {
        guard let id = state.activeBaseID else { return }
        link.disconnect()
        resetLive()
        var s = state
        s.bases[id] = nil
        s.activeBaseID = nil
        state = s
        storage.deleteHistory(id)
        history = History()
    }

    /// Settings → "Demo uden base". The real base and its data are kept.
    func setDemoMode(_ on: Bool) {
        guard on != demoMode else { return }
        saveHistory()
        link.disconnect()
        resetLive()
        state.demo = on
        demoSwitcher?(on)
        history = state.activeBaseID.map(storage.loadHistory) ?? History()
        restoreRecentReading()
        if savedBase != nil { link.activate() }
        refresh()
    }

    private func resetLive() {
        if alarm == .ringing { silencePhoneAndNotifications() }
        notifier.cancelInfo(id: Self.silenceID)
        holdingBase = false
        alarm = .idle
        inSetup = false
        latest = nil
        latestFromLink = false
        batteries = Batteries()
        firmware = nil
        linkPhase = .idle
        lastSent = nil
        baseStopPending = false
    }

    /// A reading under 15 minutes old is shown (grey) right away after launch.
    private func restoreRecentReading() {
        if let last = history.last, Date().timeIntervalSince(last.time) < Timing.forgetAfter {
            latest = last
            dataSince = last.time
        } else {
            dataSince = Date()
        }
        latestFromLink = false
    }
}
