import SwiftUI

/// Wires the store to the real base, or to the demo base in demo mode.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let store: ThermoStore
    let simulator: SimulatedBase
    private let bluetoothAccess = BluetoothAccess()

    private init() {
        let notifier = Notifier()
        let sim = SimulatedBase()
        let access = bluetoothAccess
        sim.permissionProvider = { BluetoothAccess.hasPermission }
        sim.activator = { [weak access] in access?.activate() }
        access.onChange = { [weak sim] a in sim?.setAvailability(a) }
        simulator = sim

        let links = LinkSwitch(real: BluetoothBase(), demo: sim, useDemo: false)
        store = ThermoStore(link: links, phone: PhoneAlarmPlayer(), notifier: notifier)
        links.setDemo(store.demoMode)
        store.demoSwitcher = { [weak links] on in links?.setDemo(on) }
        notifier.onAlarmTapped = { [weak store] in store?.stopAlarm() }
        notifier.onEndCook = { [weak store] in store?.endCook() }
        store.start()
        // Launched in the background (by Bluetooth or a notification button):
        // tell the store, so it doesn't hold the base as if the app were open.
        if UIApplication.shared.applicationState == .background { store.setActive(false) }
    }
}

@main
struct MadtermometerApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private var model: AppModel { .shared }

    var body: some Scene {
        WindowGroup {
            RootView(store: model.store, simulator: model.simulator)
                .preferredColorScheme(.light)
        }
        .onChange(of: scenePhase) { _, phase in
            model.store.setActive(phase == .active)
            if phase != .active { DiagnosticsLog.shared.flush() }
        }
    }
}
