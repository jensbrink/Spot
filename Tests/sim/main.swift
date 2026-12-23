import Foundation
@MainActor final class P: PhoneAlarm { var isRinging = false; func startRinging() { isRinging = true }; func stopRinging() { isRinging = false } }
@MainActor final class N: Notifying {
    func currentPermission(_ d: @escaping (NotificationPermission) -> Void) { d(.allowed) }
    func requestPermission(_ d: @escaping (NotificationPermission) -> Void) { d(.allowed) }
    func postAlarm(title: String, withSound: Bool) {}; func cancelAlarm() {}; func postInfo(id: String, title: String, body: String, after: TimeInterval, offerEndCook: Bool) {}; func cancelInfo(id: String) {}
}
func spin(_ s: Double) { let e = Date().addingTimeInterval(s); while Date() < e { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
var fails = 0
func check(_ c: Bool, _ m: String) { if !c { fails += 1; print("FAIL:", m) } else { print("ok:", m) } }
MainActor.assumeIsolated {
    let sim = SimulatedBase()
    sim.permissionProvider = { true }
    sim.activator = { sim.setAvailability(.poweredOn) }
    let storage = Storage(defaults: UserDefaults(suiteName: "s\(UUID())")!,
                          directory: FileManager.default.temporaryDirectory.appendingPathComponent("s\(UUID())"))
    let store = ThermoStore(link: sim, phone: P(), notifier: N(), storage: storage)
    store.start()
    spin(1.0); check(store.discovered.isEmpty && store.setupStep == .searching, "searching, none yet")
    spin(3.2); check(store.discovered.count == 3, "three bases (got \(store.discovered.count))")
    check(store.selectedBaseID == "4F2A", "nearest preselected")
    store.chooseBase("91C0"); store.useSelectedBase()
    spin(2.5); check(store.setupStep == .failed, "91C0 fails (\(store.setupStep))")
    store.chooseAnother(); check(store.selectedBaseID == "4F2A", "back to list, 4F2A selected")
    store.useSelectedBase()
    spin(3.5); check(store.setupStep == .done && store.latest?.internalC == 21, "done at 21° (\(store.setupStep))")
    store.finishSetup(); check(store.route == .main && store.phase == .live, "main live")
    store.tapShortcut(0) // 54°
    spin(1.0); check(store.targetAcknowledged, "base acked")
    sim.temperature = 54; spin(2.3)
    check(store.alarm == .ringing && sim.isBeeping, "alarm + base beeps")
    sim.pressButton(); check(store.alarm == .stopped && !sim.isBeeping, "base button stops all")
    sim.isStreaming = false; spin(5.6); check(store.phase == .stale, "grey after 5 s (\(store.phase))")
    sim.isStreaming = true; spin(2.5); check(store.phase == .live, "back live")
    sim.isPoweredOn = false; spin(3.0); check(store.phase == .stale || store.phase == .searching, "power off -> lost (\(store.phase), link \(store.linkPhase))")
    sim.isPoweredOn = true; spin(3.5); check(store.phase == .live, "reconnects (\(store.phase))")
    sim.setAvailability(.poweredOff); spin(0.3); check(store.phase == .bluetoothOff, "bt off")
    sim.setAvailability(.poweredOn); spin(3.5); check(store.phase == .live, "bt on -> live (\(store.phase))")
}
print(fails == 0 ? "SIM OK" : "\(fails) fails")
