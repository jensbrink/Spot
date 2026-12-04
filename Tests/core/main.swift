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

    // Store
    let defaults = UserDefaults(suiteName: "test-\(UUID())")!
    let link = FakeLink(), phone = FakePhone(), notes = FakeNotifier()
    let store = ThermoStore(link: link, phone: phone, notifier: notes, defaults: defaults, history: History())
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
    link.onEvent?(.phase(.connected))
    link.onEvent?(.reading(Reading(time: Date(), internalC: 21, ambientC: 21), valid: true))
    let exp = Date().addingTimeInterval(1.5)
    while Date() < exp { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    check(store.setupStep == .done && store.savedBase?.id == baseA, "done + saved")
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
    check(link.sent.last?.targetC == nil, "base target removed after stop")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped, "echo of stop ignored")
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(3), internalC: 59.5, ambientC: 121), valid: true))
    check(store.alarm == .stopped, "no re-arm within 1 degree")
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(4), internalC: 62, ambientC: 121), valid: true))
    check(store.alarm == .stopped, "stays stopped above target")
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(6), internalC: 58, ambientC: 121), valid: true))
    check(store.alarm == .idle, "re-armed below")
    check(link.sent.last?.targetC == 60, "base target back after re-arm")
    // Background ringing -> notification
    store.setActive(false); phone.isRinging = false
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(8), internalC: 60, ambientC: 121), valid: true))
    check(store.alarm == .ringing && !notes.alarms.isEmpty, "background notification")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped, "base button stops")
    store.setActive(true)
    // Display-rounded trigger: 59.6 shows as 60
    store.setTarget(62)
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(9), internalC: 61.6, ambientC: 121), valid: true))
    check(store.alarm == .ringing, "rings when screen shows target")
    store.stopAlarm()
    // Base beeped first and was stopped on the base
    link.onEvent?(.reading(Reading(time: Date().addingTimeInterval(10), internalC: 59.4, ambientC: 121), valid: true))
    store.setTarget(60)
    check(store.alarm == .idle, "idle at 59.4")
    link.onEvent?(.buttonPressed)
    check(store.alarm == .stopped && link.sent.last?.targetC == nil, "base-first stop syncs app")
    store.setTarget(60)
    store.unit = .fahrenheit
    check(link.sent.last?.unit == .fahrenheit, "unit synced to base")
    store.unit = .celsius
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
    check(store2.savedBase?.id == baseA && store2.target == 60 && !store2.phoneSound, "restored")
    // Edit shortcut that is the target
    store.saveShortcut(1, name: "Medium+", celsius: 62)
    check(store.target == 62 && store.shortcuts[1].name == "Medium+", "edit moves target")
    // Drag
    store.dragTarget(to: 70.4); store.endDrag(); check(store.target == 70, "drag snaps")
    // Old demo base with a non-UUID id is dropped when not in demo mode
    let d2 = UserDefaults(suiteName: "old-\(UUID())")!
    d2.set(#"{"base":{"id":"4F2A","name":"Base 4F2A"},"target":60,"phoneSound":true,"baseSound":true,"shortcuts":[],"unit":"celsius","keepAwake":true,"lowBatteryLimit":20}"#.data(using: .utf8), forKey: "indstillinger")
    let reopened = ThermoStore(link: FakeLink(), phone: FakePhone(), notifier: FakeNotifier(), defaults: d2, history: History())
    check(reopened.savedBase == nil && !reopened.demoMode && reopened.target == 60, "leftover demo base dropped, target kept")
    store.forgetBase(); check(store.savedBase == nil && store.target == nil && store.route == .setup, "forget")
}
print(failures == 0 ? "ALL OK" : "\(failures) failures")
