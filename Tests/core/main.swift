import Foundation

@MainActor final class FakePhone: PhoneAlarm {
    var isRinging = false
    var starts = 0
    func startRinging() { isRinging = true; starts += 1 }
    func stopRinging() { isRinging = false }
}
@MainActor final class FakeNotifier: Notifying {
    var alarms: [(String, Bool)] = []; var cancels = 0; var infos: [String] = []
    func currentPermission(_ done: @escaping (NotificationPermission) -> Void) { done(.allowed) }
    func requestPermission(_ done: @escaping (NotificationPermission) -> Void) { done(.allowed) }
    func postAlarm(title: String, withSound: Bool) { alarms.append((title, withSound)) }
    func cancelAlarm() { cancels += 1 }
    func postInfo(id: String, title: String, body: String) { infos.append(title) }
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

    // Store
    let defaults = UserDefaults(suiteName: "test-\(UUID())")!
    let link = FakeLink(), phone = FakePhone(), notes = FakeNotifier()
    let store = ThermoStore(link: link, phone: phone, notifier: notes, defaults: defaults, history: History())
    store.start()
    check(store.route == .setup && store.inSetup, "no base -> setup")
    check(store.setupStep == .searching, "permission -> searching rings")
    link.onEvent?(.availability(.poweredOn))
    check(link.discovering, "discovery started")
    link.onEvent?(.discovered([DiscoveredBase(id: "A", name: "Base A", strength: 0.3)]))
    link.onEvent?(.discovered([DiscoveredBase(id: "B", name: "Base B", strength: 0.9)]))
    check(store.discovered.count == 2 && store.selectedBaseID == "B", "strongest preselected")
    store.chooseBase("A"); store.useSelectedBase()
    check(store.setupStep == .connecting && link.connects == ["A"], "connecting A")
    link.onEvent?(.phase(.connected))
    link.onEvent?(.reading(Reading(time: Date(), internalC: 21, ambientC: 21), valid: true))
    let exp = Date().addingTimeInterval(1.5)
    while Date() < exp { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    check(store.setupStep == .done && store.savedBase?.id == "A", "done + saved")
    store.finishSetup()
    check(store.route == .main, "main route")
    check(store.phase == .live, "live, got \(store.phase)")

    // Target and alarm
    store.tapShortcut(1)
    check(store.target == 60 && store.pill?.text == "Telefon og base bipper ved 60°", "shortcut + pill")
    check(link.sent.last == BaseAlarmSetting(targetC: 60), "sent to base")
    check(store.baseSettingPending, "pending until ack")
    link.onEvent?(.targetAcknowledged); check(!store.baseSettingPending, "acked")
    link.onEvent?(.reading(Reading(time: Date(), internalC: 60, ambientC: 121), valid: true))
    check(store.alarm == .ringing && phone.isRinging, "rings at >= target")
    check(store.targetReached, "reached colour")
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(2), internalC: 61, ambientC: 121), valid: true))
    check(phone.starts == 1, "only once")
    store.stopAlarm()
    check(store.alarm == .stopped && !phone.isRinging && link.stops == 1, "stop lyd")
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(4), internalC: 62, ambientC: 121), valid: true))
    check(store.alarm == .stopped, "stays stopped above target")
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(6), internalC: 58, ambientC: 121), valid: true))
    check(store.alarm == .idle, "re-armed below")
    // Background ringing -> notification
    store.setActive(false); phone.isRinging = false
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(8), internalC: 60, ambientC: 121), valid: true))
    check(store.alarm == .ringing && !notes.alarms.isEmpty, "background notification")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped, "base button stops")
    store.setActive(true)
    // Toggle sounds
    store.toggleBaseSound(); check(store.pill?.text == "Basen bipper ikke" && link.sent.last?.targetC == nil, "base off")
    store.togglePhoneSound(); check(store.pill?.text == "Telefonen er lydløs", "phone off")
    check(store.summary(60) == "Ingen lyd ved 60°", "summary none")
    // Phases
    let base = store.latest!.time
    check(store.computePhase(now: base.addingTimeInterval(6)) == .frozen, "frozen at 5s")
    check(store.computePhase(now: base.addingTimeInterval(21)) == .stale, "grey at 20s")
    link.onEvent?(.phase(.searching))
    check(store.computePhase(now: base.addingTimeInterval(601)) == .searching, "searching at 10min")
    link.onEvent?(.phase(.connecting)); check(store.phase == .connecting, "reconnect -> connecting")
    link.onEvent?(.availability(.poweredOff)); check(store.phase == .bluetoothOff, "bt off")
    link.onEvent?(.availability(.poweredOn))
    // Batteries
    link.onEvent?(.phase(.connected))
    link.onEvent?(.batteries(Batteries(probe: 12, base: 64)))
    check(store.lowBatteryText == "Sonde: Lavt · 12 %" && notes.infos.count == 1, "low battery")
    link.onEvent?(.batteries(Batteries(probe: 11, base: 64))); check(notes.infos.count == 1, "warn once")
    // Persistence
    let store2 = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), defaults: defaults, history: History())
    check(store2.savedBase?.id == "A" && store2.target == 60 && !store2.phoneSound, "restored")
    // Edit shortcut that is the target
    store.saveShortcut(1, name: "Medium+", celsius: 62)
    check(store.target == 62 && store.shortcuts[1].name == "Medium+", "edit moves target")
    // Drag
    store.dragTarget(to: 70.4); store.endDrag(); check(store.target == 70, "drag snaps")
    store.forgetBase(); check(store.savedBase == nil && store.target == nil && store.route == .setup, "forget")
}
print(failures == 0 ? "ALL OK" : "\(failures) failures")
