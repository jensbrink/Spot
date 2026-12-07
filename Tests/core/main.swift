import Foundation

@MainActor final class FakePhone: PhoneAlarm {
    var isRinging = false
    var starts = 0
    func startRinging() { isRinging = true; starts += 1 }
    func stopRinging() { isRinging = false }
}
@MainActor final class FakeNotifier: Notifying {
    var alarms: [(String, Bool)] = []; var cancels = 0; var infos: [String] = []
    var scheduled: [String: (body: String, after: TimeInterval)] = [:]
    func currentPermission(_ done: @escaping (NotificationPermission) -> Void) { done(.allowed) }
    func requestPermission(_ done: @escaping (NotificationPermission) -> Void) { done(.allowed) }
    func postAlarm(title: String, withSound: Bool) { alarms.append((title, withSound)) }
    func cancelAlarm() { cancels += 1 }
    func postInfo(id: String, title: String, body: String, after: TimeInterval) {
        if after > 0 { scheduled[id] = (body, after) } else { infos.append(title) }
    }
    func cancelInfo(id: String) { scheduled[id] = nil }
}
@MainActor final class FakeLink: BaseLink {
    var onEvent: (@MainActor (BaseEvent) -> Void)?
    var hasBluetoothPermission = true
    var isSimulated: Bool { true }
    var sent: [BaseAlarmSetting] = []; var stops = 0; var connects: [String] = []; var discovering = false
    func activate() {}
    func startDiscovery() { discovering = true }
    func stopDiscovery() { discovering = false }
    func connect(to id: String) { connects.append(id) }
    func disconnect() {}
    func send(_ s: BaseAlarmSetting) { sent.append(s) }
    func stopBeep() { stops += 1 }
}

var failures = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { failures += 1; print("FAIL \(line): \(msg)") } }

MainActor.assumeIsolated {
    let baseA = "11111111-2222-3333-4444-555555555555"
    // Temprobe protocol (examples from temprobe-protocol.md)
    func bytes(_ h: String) -> [UInt8] { h.split(separator: " ").map { UInt8($0, radix: 16)! } }
    check(Temprobe.decode(characteristic: "FFF5", bytes("EA 00 E3 00 F6 FF F6 FF")) == .temperatures(internalC: 23.4, ambientC: 22.7), "temp frame")
    check(Temprobe.decode(characteristic: "fff5", bytes("F6 FF E3 00 F6 FF F6 FF")) == .temperatures(internalC: nil, ambientC: 22.7), "no reading")
    check(Temprobe.decodeTemp(0x64, 0x80) == -10, "negative clamp")
    check(Temprobe.decodeTemp(0x05, 0x80) == -0.5, "sign magnitude")
    check(Temprobe.decodeTemp(0, 0) == 0, "real zero")
    check(Temprobe.decode(characteristic: "FFF5", [1,2,3,4,5]) == .placeholder, "placeholder")
    check(Temprobe.decode(characteristic: "FFF5", bytes("EA 00 E3")) == .unknown, "bad length")
    check(Temprobe.decode(characteristic: "FFF1", bytes("24 32 64 00 00 00 00 24")) == .battery(base: 50, probe: 100), "battery")
    check(Temprobe.decode(characteristic: "FFF1", bytes("25 00 00 00 00 00 00 25")) == .alarmCleared, "cleared")
    check(Temprobe.hex(Temprobe.target(channel: 1, maximumC: 40)) == "22 01 01 68 00 00 00 22", "target 40C")
    check(Temprobe.hex(Temprobe.target(channel: 1, maximumC: 5)) == "22 01 01 29 00 00 00 22", "target 5C (test log)")
    check(Temprobe.hex(Temprobe.target(channel: 2, maximumC: nil)) == "22 02 00 00 00 00 00 22", "ambient none")
    check(Temprobe.hex(Temprobe.batteryQuery) == "24 00 00 00 00 00 00 24", "battery query")
    check(Temprobe.hex(Temprobe.cooking(true)) == "28 01 01 00 00 00 00 28", "cook start (test log)")
    check(Temprobe.hex(Temprobe.enableAlarm) == "26 01 00 00 00 00 00 26", "enable (test log)")
    check(Temprobe.hex(Temprobe.unit(fahrenheit: false)) == "23 00 05 00 00 00 00 23", "unit C")
    check(Temprobe.fahrenheit(54) == 129 && Temprobe.fahrenheit(60) == 140, "F rounding")
    check(Temprobe.sync(targetC: nil, fahrenheitDisplay: false).count == 5, "sync none")

    // Motion
    check(abs(CubicBezier.easeInOut.value(0.5) - 0.5) < 0.01, "easeInOut mid")
    check(CubicBezier.springy.value(0.5) > 1.0, "springy overshoots")
    check(abs(Breath.seconds(risePerMinute: 0.75) - 3.43) < 0.01, "breath 0.75 -> 3.4")
    check(Breath.seconds(risePerMinute: -2) == 6, "falling -> 6")
    check(Breath.seconds(risePerMinute: 10) == 2, "min 2")
    var tw = Tween(10, duration: 1, curve: .linear); tw.set(20, at: 0)
    check(abs(tw.value(at: 0.5) - 15) < 0.01, "tween mid"); tw.set(30, at: 0.5)
    check(abs(tw.value(at: 0.5) - 15) < 0.01, "retarget continuous")
    let m = BlobRadii.morph(1.0/3); check(m == .b, "morph keyframe b")
    let clock = MotionClock(); clock.tick(now: 0, frozen: false); clock.tick(now: 0.05, frozen: true)
    check(clock.time == 0, "frozen does not advance")
    // Units
    check(TempUnit.fahrenheit.label(60) == "140°", "F label")
    check(abs(TempUnit.fahrenheit.snap(60.2) - 60.0) < 0.3, "F snap")
    check(Format.clock(Date(timeIntervalSince1970: 0)).contains("."), "clock dot")

    // History
    var h = History(); let t0 = Date()
    for i in 0..<91 { h.append(Reading(time: t0.addingTimeInterval(Double(i*2)), internalC: 10 + Double(i*2)/60*0.75, ambientC: 120)) }
    let rise = h.risePerMinute(now: t0.addingTimeInterval(180))
    check(abs(rise - 0.75) < 0.01, "rise 0.75 got \(rise)")
    h.append(Reading(time: t0.addingTimeInterval(240), internalC: 12, ambientC: nil))
    check(h.segments(from: t0, to: t0.addingTimeInterval(300)).count == 2, "gap splits")
    let seg = h.segments(from: t0.addingTimeInterval(61), to: t0.addingTimeInterval(180))
    check(seg.first?.first?.time == t0.addingTimeInterval(60), "includes point before window")
    var long: [Reading] = []
    for i in 0..<10_800 { long.append(Reading(time: t0.addingTimeInterval(Double(i * 2)), internalC: Double(i % 100), ambientC: nil)) }
    let thin = long.thinned(to: 342)
    check(thin.count <= 342 && thin.last == long.last, "thinned to screen width, newest kept")

    // Store
    func tempStorage() -> Storage {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mt-\(UUID())")
        return Storage(defaults: UserDefaults(suiteName: "mt-\(UUID())")!, directory: dir)
    }
    func reading(_ c: Double, _ dt: Double = 0) -> BaseEvent {
        .reading(Reading(time: Date().addingTimeInterval(dt), internalC: c, ambientC: 121), valid: true)
    }
    let storage = tempStorage()
    let link = FakeLink(), phone = FakePhone(), notes = FakeNotifier()
    let store = ThermoStore(link: link, phone: phone, notifier: notes, storage: storage)
    store.start()
    check(store.route == .setup && store.inSetup, "no base -> setup")
    check(store.setupStep == .searching, "permission -> searching rings")
    link.onEvent?(.availability(.poweredOn))
    check(link.discovering, "discovery started")
    link.onEvent?(.discovered([DiscoveredBase(id: baseA, name: "Base A", strength: 0.3)]))
    link.onEvent?(.discovered([DiscoveredBase(id: "B", name: "Base B", strength: 0.9)]))
    check(store.discovered.count == 2 && store.selectedBaseID == "B", "strongest preselected")
    store.chooseBase(baseA); store.useSelectedBase()
    check(store.setupStep == .connecting && link.connects == [baseA], "connecting A")
    func wait(_ s: Double) { let e = Date().addingTimeInterval(s); while Date() < e { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
    link.onEvent?(.phase(.connected))
    link.onEvent?(reading(21))
    wait(1.5)
    check(store.setupStep == .done && store.savedBase?.id == baseA, "done + saved")
    store.finishSetup()
    check(store.route == .main && store.phase == .live, "main, live")

    // Target and alarm
    store.tapShortcut(1)
    check(store.target == 60 && store.pill?.text == "Telefon og base bipper ved 60°", "shortcut + pill")
    check(link.sent.last == BaseAlarmSetting(targetC: 60), "sent to base")
    check(store.baseSettingPending, "pending until ack")
    link.onEvent?(.targetAcknowledged); check(!store.baseSettingPending, "acked")
    link.onEvent?(reading(60))
    check(store.alarm == .ringing && phone.isRinging && store.targetReached, "rings at target")
    link.onEvent?(reading(61, 2))
    check(phone.starts == 1, "only once")
    store.stopAlarm()
    check(store.alarm == .stopped && !phone.isRinging && link.stops == 1, "stop lyd")
    check(link.sent.last?.targetC == nil, "base target removed after stop")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped, "echo of stop ignored")
    link.onEvent?(reading(59.5, 3))
    check(store.alarm == .stopped, "no re-arm within 1 degree")
    link.onEvent?(reading(58, 4))
    check(store.alarm == .idle && link.sent.last?.targetC == 60, "re-armed below, base target back")
    store.setActive(false); phone.isRinging = false
    link.onEvent?(reading(60, 5))
    check(store.alarm == .ringing && !notes.alarms.isEmpty, "background notification")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped, "base button stops")
    store.setActive(true)
    store.setTarget(62)
    link.onEvent?(reading(61.6, 6))
    check(store.alarm == .ringing, "rings when screen shows target")
    store.stopAlarm()
    link.onEvent?(reading(59.4, 7))
    store.setTarget(60)
    check(store.alarm == .idle, "idle at 59.4")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped && link.sent.last?.targetC == nil, "base-first stop syncs app")
    store.setTarget(60)
    store.unit = .fahrenheit
    check(link.sent.last?.unit == .fahrenheit, "unit synced to base")
    store.unit = .celsius

    // Ring drag needs a deliberate start
    check(store.beginTargetDrag(), "drag allowed with contact")
    store.dragTarget(to: 70.4); store.endDrag()
    check(store.target == 70 && !store.dragging, "drag snaps")
    store.setTarget(60)

    // Timeline without data
    link.onEvent?(reading(50, 8))
    let last = store.latest!.time
    check(store.computePhase(now: last.addingTimeInterval(4)) == .live, "live under 5 s")
    check(store.computePhase(now: last.addingTimeInterval(6)) == .stale, "grey at 5 s")
    check(store.computePhase(now: last.addingTimeInterval(14 * 60)) == .stale, "still grey at 14 min")
    check(store.computePhase(now: last.addingTimeInterval(16 * 60)) == .connecting, "connected, no data after 15 min")
    store.refresh(at: Date().addingTimeInterval(20))
    check(store.probeSilent && store.notice == "Ingen måling fra sonden. Tag den ud af laderen.", "probe silent text")

    // Losing the base
    link.onEvent?(.phase(.searching))
    check(notes.scheduled["forbindelse"]?.after == 30, "lost notification scheduled")
    check(notes.scheduled["forbindelse"]?.body == "Basen bipper ved 60°, hvis den er tændt.", "lost notification text")
    store.refresh(at: Date().addingTimeInterval(5))
    check(store.notice == nil, "no notice before 20 s")
    store.refresh(at: Date().addingTimeInterval(25))
    check(store.notice == "Basen bipper ved 60°, hvis den er tændt", "base notice after 20 s")
    check(store.computePhase(now: last.addingTimeInterval(16 * 60)) == .searching, "search state after 15 min")
    check(store.target == 60, "target kept through outage")

    // Locked without contact
    let refusals = store.refusals
    store.tapShortcut(2)
    check(store.target == 60 && store.refusals == refusals + 1, "shortcut refused")
    check(store.pill?.text == "Målet kan ikke ændres uden forbindelse til basen", "lock pill")
    check(!store.beginTargetDrag() && !store.dragging, "drag refused")
    store.toggleBaseSound(); check(store.baseSound && store.refusals == refusals + 3, "base toggle refused")
    check(!store.canEditShortcut(1) && store.canEditShortcut(0), "only current target's shortcut locked")
    store.togglePhoneSound(); check(!store.phoneSound, "phone toggle allowed")
    store.refresh(at: Date().addingTimeInterval(25))
    check(store.notice == "Basen bipper ved 60°, hvis den er tændt", "notice independent of phone sound")
    store.togglePhoneSound()

    // Reconnect: straight back in
    let sentBefore = link.sent.count
    link.onEvent?(.phase(.connected))
    check(notes.scheduled["forbindelse"] == nil, "lost notification cancelled")
    check(link.sent.count == sentBefore + 1 && link.sent.last?.targetC == 60, "target resent on reconnect")
    link.onEvent?(reading(52, 9))
    check(store.phase == .live && store.target == 60, "live again with target")

    // Stop during an outage reaches the base on reconnect
    link.onEvent?(reading(60, 10))
    check(store.alarm == .ringing, "ringing")
    link.onEvent?(.phase(.searching))
    let stops = link.stops
    store.stopAlarm()
    check(link.stops == stops, "no stop sent without contact")
    store.refresh(at: Date().addingTimeInterval(25))
    check(store.notice == "Basen bipper måske stadig", "maybe still beeping")
    link.onEvent?(.phase(.connected))
    check(link.stops == stops + 1 && link.sent.last?.targetC == nil, "stop delivered on reconnect")

    // Batteries
    link.onEvent?(.batteries(Batteries(probe: 12, base: 64)))
    check(store.lowBatteryText == "Sonde: Lavt · 12 %" && notes.infos.count == 1, "low battery")
    link.onEvent?(.batteries(Batteries(probe: 22, base: 64))); link.onEvent?(.batteries(Batteries(probe: 12, base: 64)))
    check(notes.infos.count == 1, "warning re-arms only 5 % above the limit")

    // Saved per base
    store.setActive(false) // saves history
    let reopened = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), storage: storage)
    check(reopened.savedBase?.id == baseA && reopened.target == 60, "restored base and target")
    check(reopened.history.points.count == store.history.points.count, "history restored")
    check(reopened.phase != .live, "restored reading is not live")
    store.setDemoMode(true)
    check(store.savedBase == nil && store.demoMode && store.history.points.isEmpty, "demo has its own state")
    store.setDemoMode(false)
    check(store.savedBase?.id == baseA && store.target == 60 && !store.history.points.isEmpty, "real base back after demo")
    // Choosing a known base again brings its state back
    store.beginSetup()
    link.onEvent?(.discovered([DiscoveredBase(id: baseA, name: "Base A", strength: 0.8)]))
    store.chooseBase(baseA); store.useSelectedBase()
    link.onEvent?(.phase(.connected)); link.onEvent?(reading(30, 11))
    wait(1.5)
    check(store.setupStep == .done && store.target == 60 && store.history.points.count > 5, "known base: target and history back")
    check(link.sent.last?.targetC == 60, "known base gets its target")
    store.finishSetup()
    store.forgetBase()
    check(store.savedBase == nil && store.target == nil && store.route == .setup, "forget")
    let afterForget = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), storage: storage)
    check(afterForget.state.bases[baseA] == nil && storage.loadHistory(baseA).points.isEmpty, "forget deletes only its data")

    // Three modes and the six-hour cook
    @MainActor func cookStore(lastReadingAgo: TimeInterval, target: Double?) -> (ThermoStore, FakeLink, Storage) {
        let st = tempStorage()
        var saved = SavedState()
        saved.bases[baseA] = BaseRecord(name: "Base A", target: target, baseSound: true,
                                        lastUsed: Date().addingTimeInterval(-lastReadingAgo))
        saved.activeReal = baseA
        st.save(saved)
        var h = History()
        for i in stride(from: 300.0, through: 0, by: -10) {
            h.append(Reading(time: Date().addingTimeInterval(-lastReadingAgo - i), internalC: 50, ambientC: 120))
        }
        st.saveHistory(h, baseA)
        let l = FakeLink()
        let m = ThermoStore(link: l, phone: FakePhone(), notifier: FakeNotifier(), storage: st)
        m.start()
        return (m, l, st)
    }

    let (recent, _, _) = cookStore(lastReadingAgo: 60, target: 60)
    check(recent.route == .main && recent.phase == .stale, "opened 1 min after data: main, grey")
    recent.refresh(at: Date().addingTimeInterval(15 * 60))
    check(recent.route == .waiting, "15 min without data: waiting screen")

    let (fresh, freshLink, _) = cookStore(lastReadingAgo: 16 * 60, target: 60)
    check(fresh.route == .waiting, "opened 16 min after data: waiting screen")
    check(fresh.target == 60, "target cached while waiting")
    freshLink.onEvent?(.availability(.poweredOn))
    freshLink.onEvent?(.phase(.connected))
    check(freshLink.sent.last?.targetC == 60, "cached target re-sent on connect")
    check(fresh.route == .waiting, "connected but no reading yet: still waiting")
    freshLink.onEvent?(reading(55))
    check(fresh.route == .main && fresh.phase == .live, "first reading: main screen")
    check(fresh.history.points.count > 20, "graph keeps the earlier readings")

    let (cold, coldLink, coldStorage) = cookStore(lastReadingAgo: 2 * 3600, target: 60)
    check(cold.route == .waiting && cold.target == 60, "opened 2 h later: waiting, target cached")
    cold.refresh(at: Date().addingTimeInterval(4 * 3600 + 60))
    check(cold.target == nil, "target expires 6 h after the last reading")
    check(cold.history.points.isEmpty, "old readings dropped after 6 h")
    coldLink.onEvent?(.availability(.poweredOn))
    coldLink.onEvent?(.phase(.connected))
    check(coldLink.sent.last?.targetC == nil, "base gets no target after expiry")
    check(coldStorage.loadState().bases[baseA]?.target == nil, "expiry saved")

    let (expired, expiredLink, _) = cookStore(lastReadingAgo: 7 * 3600, target: 60)
    check(expired.target == nil && expired.history.points.isEmpty, "opened after 7 h: cold start")
    expiredLink.onEvent?(.availability(.poweredOn))
    expiredLink.onEvent?(.phase(.connected))
    check(expiredLink.sent.last?.targetC == nil, "cold start sends no target")

    let (ringing, ringLink, _) = cookStore(lastReadingAgo: 0, target: 60)
    ringLink.onEvent?(.availability(.poweredOn)); ringLink.onEvent?(.phase(.connected))
    ringLink.onEvent?(reading(61))
    check(ringing.alarm == .ringing, "ringing")
    ringLink.onEvent?(.phase(.searching))
    ringing.refresh(at: Date().addingTimeInterval(20 * 60))
    check(ringing.route == .main, "ringing alarm keeps the main screen")
    ringing.stopAlarm()
    ringing.refresh(at: Date().addingTimeInterval(20 * 60))
    check(ringing.route == .waiting, "after stop: waiting screen")

    // Migration from version 1
    for (id, real) in [(baseA, true), ("4F2A", false)] {
        let st = tempStorage()
        try? FileManager.default.createDirectory(at: st.directory, withIntermediateDirectories: true)
        var old = History(); old.append(Reading(time: Date(), internalC: 40, ambientC: nil))
        try? JSONEncoder().encode(old).write(to: st.directory.appendingPathComponent("historik.json"))
        st.defaults.set(#"{"base":{"id":"\#(id)","name":"Base X"},"target":60,"phoneSound":false,"baseSound":false,"shortcuts":[],"unit":"celsius","keepAwake":true,"lowBatteryLimit":25}"#.data(using: .utf8), forKey: "indstillinger")
        let m = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), storage: st)
        let rec = m.state.bases[id]
        check(m.state.version == 2 && rec?.target == 60 && rec?.baseSound == false, "migrated record (\(id))")
        check(!m.phoneSound && m.lowBatteryLimit == 25 && m.shortcuts == Shortcut.defaults, "migrated settings (\(id))")
        check(st.loadHistory(id).points.count == 1, "migrated history (\(id))")
        check(real ? m.savedBase?.id == id : (m.savedBase == nil && m.state.activeDemo == id), "real vs demo base (\(id))")
        check(st.defaults.data(forKey: "indstillinger") == nil, "old key removed")
    }
}
print(failures == 0 ? "ALL OK" : "\(failures) failures")
