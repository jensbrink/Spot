import SwiftUI

/// Wires the store to the real or simulated base.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let store: ThermoStore
    /// Set while the app runs without the real protocol.
    let simulator: SimulatedBase?
    private let bluetoothAccess: BluetoothAccess?

    private init() {
        let notifier = Notifier()
        let link: BaseLink
        if BaseProtocol.isConfigured {
            link = BluetoothBase()
            simulator = nil
            bluetoothAccess = nil
        } else {
            let sim = SimulatedBase()
            let access = BluetoothAccess()
            sim.permissionProvider = { BluetoothAccess.hasPermission }
            sim.activator = { [weak access] in access?.activate() }
            access.onChange = { [weak sim] a in sim?.setAvailability(a) }
            link = sim
            simulator = sim
            bluetoothAccess = access
        }
        store = ThermoStore(link: link, phone: PhoneAlarmPlayer(), notifier: notifier)
        notifier.onAlarmTapped = { [weak store] in store?.stopAlarm() }
        store.start()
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
        }
    }
}
