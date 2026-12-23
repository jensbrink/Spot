import Foundation

@MainActor final class FakePhone: PhoneAlarm {
    var isRinging = false
    var starts = 0
    func startRinging() { isRinging = true; starts += 1 }
    func stopRinging() { isRinging = false }
}
@MainActor final class FakeNotifier: Notifying {
    var alarms: [(String, Bool)] = []; var cancels = 0; var infos: [String] = []
    var scheduled: [String: (title: String, body: String, after: TimeInterval)] = [:]
    func currentPermission(_ done: @escaping (NotificationPermission) -> Void) { done(.allowed) }
    func requestPermission(_ done: @escaping (NotificationPermission) -> Void) { done(.allowed) }
    func postAlarm(title: String, withSound: Bool) { alarms.append((title, withSound)) }
    func cancelAlarm() { cancels += 1 }
    func postInfo(id: String, title: String, body: String, after: TimeInterval, offerEndCook: Bool) {
        if after > 0 { scheduled[id] = (title, body, after) } else { infos.append(title) }
    }
    func cancelInfo(id: String) { scheduled[id] = nil }
}
@MainActor final class FakeLink: BaseLink {
    var onEvent: (@MainActor (BaseEvent) -> Void)?
    var hasBluetoothPermission = true
    var isSimulated: Bool { true }
    var sent: [BaseAlarmSetting] = []; var stops = 0; var connects: [String] = []; var discovering = false
    var disconnects = 0
    func activate() {}
    func startDiscovery() { discovering = true }
    func stopDiscovery() { discovering = false }
    func connect(to id: String) { connects.append(id) }
    func disconnect() { disconnects += 1 }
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

    // History: 15-second buckets locked to the clock
    let t0 = Date(timeIntervalSince1970: 1_800_000_000) // :00 of a minute (divisible by 15)
    var h = History()
    for i in 0..<91 { h.append(Reading(time: t0.addingTimeInterval(Double(i * 2)), internalC: 10 + Double(i * 2) / 60 * 0.75, ambientC: 120)) }
    check(h.points.count == 13, "180 s of readings -> 13 buckets (got \(h.points.count))")
    check(h.points[0].time == t0.addingTimeInterval(7.5), "bucket timed at its middle")
    let firstAvg = (0..<8).map { 10 + Double($0 * 2) / 60 * 0.75 }.reduce(0, +) / 8
    check(abs(h.points[0].internalC - firstAvg) < 1e-9, "bucket holds the average")
    let rise = h.risePerMinute(now: t0.addingTimeInterval(180))
    check(abs(rise - 0.75) < 0.02, "rise 0.75 from buckets, got \(rise)")
    h.append(Reading(time: t0.addingTimeInterval(210), internalC: 12, ambientC: nil)) // one bucket missing
    check(h.segments(from: t0, to: t0.addingTimeInterval(300)).count == 1, "one missing bucket is not a gap")
    h.append(Reading(time: t0.addingTimeInterval(260), internalC: 12, ambientC: nil)) // two missing
    check(h.segments(from: t0, to: t0.addingTimeInterval(300)).count == 2, "two missing buckets break the line")
    let seg = h.segments(from: t0.addingTimeInterval(61), to: t0.addingTimeInterval(180))
    check(seg.first?.first?.time == t0.addingTimeInterval(52.5), "includes point before window")
    // Drawn points: shared by curve and scrubbing
    let newest = Reading(time: t0.addingTimeInterval(268), internalC: 12.4, ambientC: nil)
    let runs = h.drawnRuns(from: t0.addingTimeInterval(30), to: t0.addingTimeInterval(270), latest: newest)
    check(runs.last?.last == newest, "line ends at the newest raw reading")
    check(History.nearest(to: t0.addingTimeInterval(269), in: runs, from: t0.addingTimeInterval(30)) == newest, "newest point scrubbable")
    check(History.nearest(to: t0.addingTimeInterval(38), in: runs, from: t0.addingTimeInterval(30))?.time == t0.addingTimeInterval(37.5), "nearest drawn point")
    check(History.nearest(to: t0.addingTimeInterval(0), in: runs, from: t0.addingTimeInterval(30))?.time == t0.addingTimeInterval(37.5), "point before window not scrubbable")
    let staleNewest = Reading(time: t0.addingTimeInterval(400), internalC: 1, ambientC: nil)
    check(h.drawnRuns(from: t0, to: t0.addingTimeInterval(500), latest: staleNewest).last?.last != staleNewest, "newest not joined across a gap")
    check(Format.clockSeconds(t0).split(separator: ".").count == 3, "clock with seconds")
    // Old raw history converts to buckets
    var raw: [Reading] = []
    for i in 0..<30 { raw.append(Reading(time: t0.addingTimeInterval(Double(i * 2)), internalC: Double(i), ambientC: nil)) }
    let oldJSON = "{\"points\":" + String(data: try! JSONEncoder().encode(raw), encoding: .utf8)! + "}"
    let old = try! JSONDecoder().decode(History.self, from: oldJSON.data(using: .utf8)!)
    check(old.points.count == 30 && old.normalized().points.count == 4, "old raw history -> buckets")
    let roundTrip = try! JSONDecoder().decode(History.self, from: JSONEncoder().encode(h))
    check(roundTrip.normalized().points.count == h.points.count, "new history stays as is")
    // Gentle curve: through every point, never beyond neighbouring values
    let xs: [Double] = [0, 10, 20, 30, 40, 50], ys: [Double] = [10, 10, 30, 31, 31, 20]
    let curve = GentleCurve.segments(xs: xs, ys: ys)
    check(curve.count == 5 && curve.enumerated().allSatisfy { $0.element.to.x == xs[$0.offset + 1] && $0.element.to.y == ys[$0.offset + 1] }, "curve passes through points")
    var overshoot = false
    for (k, c) in curve.enumerated() {
        let lo = min(ys[k], ys[k + 1]), hi = max(ys[k], ys[k + 1])
        for step in 0...20 {
            let t = Double(step) / 20, u = 1 - t
            let y = u*u*u*ys[k] + 3*u*u*t*c.c1.y + 3*u*t*t*c.c2.y + t*t*t*c.to.y
            if y < lo - 1e-9 || y > hi + 1e-9 { overshoot = true }
        }
    }
    check(!overshoot, "curve never overshoots (no fake peaks)")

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
    check(notes.scheduled["forbindelse"] == nil, "no silence notification while the app is open")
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
    check(reopened.history.points.count == store.history.points.count && !store.history.points.isEmpty, "history restored")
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
    check(store.setupStep == .done && store.target == 60 && store.history.points.count >= 1, "known base: target and history back")
    check(link.sent.last?.targetC == 60, "known base gets its target")
    store.finishSetup()
    store.forgetBase()
    check(store.savedBase == nil && store.target == nil && store.route == .setup, "forget")
    let afterForget = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), storage: storage)
    check(afterForget.state.bases[baseA] == nil && storage.loadHistory(baseA).points.isEmpty, "forget deletes only its data")

    // An AiLink case: no base alarm, so the phone is the only one that can beep.
    do {
        let st = tempStorage(), l = FakeLink(), notes = FakeNotifier()
        let s = ThermoStore(link: l, phone: FakePhone(), notifier: notes, storage: st)
        s.beginSetup()
        l.onEvent?(.discovered([DiscoveredBase(id: baseA, name: "Base A", strength: 0.8, kind: .ailink)]))
        s.chooseBase(baseA); s.useSelectedBase()
        l.onEvent?(.phase(.connected)); l.onEvent?(reading(30, 0))
        wait(1.5)
        s.finishSetup()
        check(s.baseKind == .ailink && s.state.bases[baseA]?.kind == .ailink, "kind saved")
        check(!s.baseSound && !s.baseSettingPending, "no base sound")
        s.toggleBaseSound()
        check(!s.baseSound, "base sound can't be turned on")
        _ = s.setTarget(60)
        check(s.target == 60 && l.sent.last?.targetC == nil, "target stays in the phone")
        check(s.summary(60) == "Telefonen bipper ved 60°", "summary names only the phone")
        s.setActive(false)
        l.onEvent?(.phase(.searching))
        let body = notes.scheduled["forbindelse"]?.body ?? ""
        check(body.hasPrefix("Ligger sonden i basen?") && body.contains("Telefonen kan ikke"), "outage text for a case: \(body)")
        let again = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), storage: st)
        check(again.baseKind == .ailink, "kind survives restart")
    }

    // Three modes and the six-hour cook
    @MainActor func cookStore(lastReadingAgo: TimeInterval, target: Double?,
                              notes: FakeNotifier? = nil) -> (ThermoStore, FakeLink, Storage) {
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
        let m = ThermoStore(link: l, phone: FakePhone(), notifier: notes ?? FakeNotifier(), storage: st)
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
    check(fresh.history.points.count > 20, "graph keeps the earlier readings (\(fresh.history.points.count))")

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

    // The 20-second notification (in the background, re-armed with every reading)
    let bgNotes = FakeNotifier()
    let (bg, bgLink, bgStorage) = cookStore(lastReadingAgo: 0, target: 60, notes: bgNotes)
    bgLink.onEvent?(.availability(.poweredOn)); bgLink.onEvent?(.phase(.connected))
    bgLink.onEvent?(reading(50))
    check(bgNotes.scheduled["forbindelse"] == nil, "nothing armed in the foreground")
    bg.setActive(false)
    let armed = bgNotes.scheduled["forbindelse"]
    check(armed != nil && armed!.after > 19 && armed!.after <= 20, "armed 20 s after the last reading")
    check(armed?.title == "Ingen nye målinger" && armed?.body == "Basen bipper ved 60°, hvis den er tændt.", "default text")
    bgLink.onEvent?(.reading(Reading(time: Date(), internalC: 0, ambientC: nil), valid: false))
    check(bgNotes.scheduled["forbindelse"]?.title == "Sonden sender ingen måling"
          && bgNotes.scheduled["forbindelse"]?.body == "Er målingen færdig?", "probe silent text")
    bgLink.onEvent?(reading(51))
    check(bgNotes.scheduled["forbindelse"]?.title == "Ingen nye målinger", "re-armed on data")
    bgLink.onEvent?(.phase(.searching))
    check(bgNotes.scheduled["forbindelse"]?.title == "Forbindelsen til basen er tabt", "base gone text")
    bg.setActive(true)
    check(bgNotes.scheduled["forbindelse"] == nil, "cancelled when the app opens")

    // "Afslut måling"
    bgLink.onEvent?(.phase(.connected)); bgLink.onEvent?(reading(52))
    check(bg.route == .main && bg.target == 60, "cooking")
    bg.setActive(false)
    bg.endCook()
    check(bg.target == nil && bg.cookEnded && bg.route == .waiting, "ended: no target, waiting screen")
    check(bgLink.sent.last?.targetC == nil, "base told at once when connected")
    check(!bg.history.points.isEmpty, "finished curve kept for the graph")
    check(bgNotes.scheduled["forbindelse"] == nil, "no silence notification after ending")
    bgLink.onEvent?(.reading(Reading(time: Date(), internalC: 0, ambientC: nil), valid: false))
    check(bg.route == .waiting, "probe in charger: stays waiting")
    let reopenedEnded = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), storage: bgStorage)
    reopenedEnded.start()
    check(reopenedEnded.route == .waiting && reopenedEnded.target == nil, "ended cook survives a restart")
    bgLink.onEvent?(reading(21, 1))
    check(bg.route == .main && !bg.cookEnded && bg.history.points.count == 1 && bg.target == nil, "next reading: fresh cook")

    let (offline, offLink, _) = cookStore(lastReadingAgo: 0, target: 60)
    offLink.onEvent?(.availability(.poweredOn)); offLink.onEvent?(.phase(.connected)); offLink.onEvent?(reading(50))
    offLink.onEvent?(.phase(.searching))
    offline.endCook()
    check(offline.route == .waiting && offline.target == nil, "ended without contact")
    offLink.onEvent?(.phase(.connected))
    check(offLink.sent.last?.targetC == nil, "base gets no target at the next connect")

    // Holding the base: only while the app is open or a cook is going on
    let (hold, holdLink, _) = cookStore(lastReadingAgo: 0, target: 60)
    holdLink.onEvent?(.availability(.poweredOn))
    check(holdLink.connects.count == 1, "connects when open")
    holdLink.onEvent?(.phase(.connected)); holdLink.onEvent?(reading(50))
    hold.setActive(false)
    check(holdLink.disconnects == 0 && hold.cookActive, "cook with target: holds the base in the background")
    hold.refresh(at: Date().addingTimeInterval(3 * 3600))
    check(holdLink.disconnects == 0, "still holds after 3 h without data (long cook safe)")
    hold.endCook()
    check(holdLink.disconnects == 1 && !hold.cookActive, "ended in the background: base released")
    holdLink.onEvent?(.availability(.poweredOn))
    check(holdLink.connects.count == 1, "released base is not reconnected in the background")
    hold.setActive(true)
    check(holdLink.connects.count == 2, "opening the app connects again")

    let (look, lookLink, _) = cookStore(lastReadingAgo: 0, target: nil)
    lookLink.onEvent?(.availability(.poweredOn)); lookLink.onEvent?(.phase(.connected)); lookLink.onEvent?(reading(21))
    look.setActive(false)
    check(lookLink.disconnects == 0, "no target, fresh data: still a cook")
    look.refresh(at: Date().addingTimeInterval(16 * 60))
    check(lookLink.disconnects == 1, "no target, 15 min without data: base released")

    let (open, openLink, _) = cookStore(lastReadingAgo: 0, target: nil)
    openLink.onEvent?(.availability(.poweredOn)); openLink.onEvent?(.phase(.connected))
    open.refresh(at: Date().addingTimeInterval(16 * 60))
    check(openLink.disconnects == 0, "app open: always holds")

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

// AiLink probe case (AIBBQ): vectors from a real case and the vendor library.
do {
    func h(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }
    let mac = h("E8 AA 00 ED B6 01"), cid = h("00 55")
    check(AiLink.tea16((0..<16).map { UInt8(truncatingIfNeeded: $0 * 17 + 3) })
          == h("75 7D 72 DD 90 75 14 F8 BC 6A 85 03 C6 68 D8 1F"), "TEA matches vendor library")
    check(AiLink.tea16(h("E9 B9 F7 10 69 A6 23 CA E8 AB D0 33 5C 72 5B A6"))
          == h("82 45 8E 4A 3D 65 80 4D 33 16 7E 71 F3 85 96 BA"), "TEA matches case answer 1")
    check(AiLink.tea16(h("6F 0C 72 5B E5 74 65 51 A9 73 AF 14 AA 67 04 B7"))
          == h("F3 2C F6 57 49 B6 72 A2 C7 82 D8 31 AE EA 9A 13"), "TEA matches case answer 2")
    check(AiLink.handshake(0x23, h("E9 B9 F7 10 69 A6 23 CA E8 AB D0 33 5C 72 5B A6")).last == 0x3E, "handshake checksum")
    check(AiLink.versionQuery == h("A6 01 46 47 6A"), "version query")
    check(AiLink.a7([1, 1], cid: cid, mac: mac) == h("A7 00 55 02 E8 FE 3D 7A"), "A7 frame")
    let st = AiLink.decode(h("A7 00 55 19 EB FE 00 B9 D3 54 EA E7 03 47 FC 09 3B 13 B2 BC B7 4D 16 00 62 B9 B7 54 EC 3F 7A"), cid: cid, mac: mac)
    check(st == .status(.init(caseBattery: 100, caseCharging: false,
                              probes: [.init(foodC: 25, ambientC: nil, battery: 99)])), "status decoded: \(st)")
    if case .status(let s) = AiLink.decode(h("A7 00 55 19 EB FE 00 B9 D3 54 EA E7 03 47 FC 09 3B 13 B2 BC B7 4E 16 00 62 B9 B7 54 EC 40 7A"), cid: cid, mac: mac) {
        check(s.probes.first?.foodC == 26, "26 degrees")
    } else { check(false, "second status") }
    check(AiLink.decode(h("A7 00 55 19 EB FE 00 B9 D3 54 EA E7 03 47 FC 09 3B 13 B2 BC B7 4E 16 00 62 B9 B7 54 EC 41 7A"), cid: cid, mac: mac) == .invalid, "bad checksum rejected")
    check(AiLink.decode(h("A6 17 46 00 42 54 32 34 48 31 53 31 2E 30 2E 30 5F 30 31 32 33 31 31 31 32 FC 6A"), cid: cid, mac: mac) == .version("BT24H1S1.0.0_01231112"), "version")
    check(AiLink.decode(h("A6 02 37 00 39 6A"), cid: cid, mac: mac) == .other, "time ack")
    check(AiLink.decode(AiLink.a6([0x38, 0x01]), cid: cid, mac: mac) == .timeRequest, "time request")
    if case .challenge(let c) = AiLink.decode(h("A6 11 23 C9 2C CB 63 23 D6 3F 58 54 B9 E5 30 A2 CC AF 47 6D"), cid: cid, mac: mac) {
        check(AiLink.handshake(0x24, AiLink.tea16(c)) == h("A6 11 24 AB 4D D0 8C 37 8E 0C 22 57 AA A8 A9 B9 62 BD 6B 11"), "reply as sent in test")
    } else { check(false, "challenge") }
    let block = h("00 55 00 03 00 01 E8 AA 00 ED B6 01")
    check(AiLink.advert([0x49, 0x6E] + block) == .init(cid: cid, mac: mac), "advert with company id")
    check(AiLink.advert(block) == .init(cid: cid, mac: mac), "advert without company id")
    check(AiLink.advert(h("00 3F 00 03 00 01 E8 AA 00 ED B6 01")) == nil, "bare probe not a case")
    var asm = AiLink.Assembler()
    let whole = h("A7 00 55 19 EB FE 00 B9 D3 54 EA E7 03 47 FC 09 3B 13 B2 BC B7 4D 16 00 62 B9 B7 54 EC 3F 7A")
    check(asm.add(Array(whole[0..<20])).isEmpty, "half a frame waits")
    check(asm.add(Array(whole[20...]) + h("A6 02 37 00 39 6A") + [0xA6]) == [whole, h("A6 02 37 00 39 6A")], "frames rebuilt and split")
    check(asm.add(h("11 23") + Array(repeating: 1, count: 17)).count == 1, "handshake frame (no end byte)")
    check(asm.add([0x00, 0x13] + h("A6 01 46 47 6A")) == [h("A6 01 46 47 6A")], "junk skipped")
    check(AiLink.temperature(0x40, 5) == -5 && AiLink.temperature(0x80, 212) == 100, "sign and fahrenheit")
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
    let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 20, minute: 6, second: 31))!
    check(AiLink.syncTime(d, calendar: cal) == h("A6 08 37 1A 0C 17 14 06 1F 03 B8 6A"), "time sync frame as sent in test")
}
print(failures == 0 ? "ALL OK" : "\(failures) failures")
