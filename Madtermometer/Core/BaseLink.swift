import Foundation

/// Everything the base can tell the app.
enum BaseEvent {
    case availability(BluetoothAvailability)
    case discovered([DiscoveredBase])
    case phase(LinkPhase)
    /// `valid == false` means the base sent a value it marks as unusable.
    case reading(Reading, valid: Bool)
    case batteries(Batteries)
    case firmware(String)
    /// The base confirmed the alarm setting the app sent.
    case targetAcknowledged
    /// The base reports its alarm as cleared: a press on its button,
    /// or the echo of our own stop command.
    case buttonPressed
}

/// What the app wants the base to hold: the target it beeps at (nil: no beep)
/// and the unit on its display.
struct BaseAlarmSetting: Equatable {
    var targetC: Double?
    var unit: TempUnit = .celsius
}

/// The transport to the thermometer base. The real Bluetooth protocol is not
/// known yet, so the app ships with `SimulatedBase`. `BluetoothBase` holds the
/// CoreBluetooth plumbing and only needs the protocol details filled in.
@MainActor
protocol BaseLink: AnyObject {
    var onEvent: (@MainActor (BaseEvent) -> Void)? { get set }

    /// True when iPhone has already given the app access to Bluetooth.
    var hasBluetoothPermission: Bool { get }

    /// Creates the Bluetooth manager. This is what shows iPhone's permission dialog.
    func activate()

    func startDiscovery()
    func stopDiscovery()

    /// Keeps trying to reach this base until `disconnect()` is called.
    func connect(to id: String)
    func disconnect()

    func send(_ setting: BaseAlarmSetting)
    func stopBeep()

    var isSimulated: Bool { get }
}

/// Forwards to the real base or the demo base. Only the active one's events pass.
@MainActor
final class LinkSwitch: BaseLink {
    var onEvent: (@MainActor (BaseEvent) -> Void)?
    private let real: BaseLink
    private let demo: BaseLink
    private(set) var useDemo: Bool

    init(real: BaseLink, demo: BaseLink, useDemo: Bool) {
        self.real = real
        self.demo = demo
        self.useDemo = useDemo
        real.onEvent = { [weak self] e in
            guard let self, !self.useDemo else { return }
            self.onEvent?(e)
        }
        demo.onEvent = { [weak self] e in
            guard let self, self.useDemo else { return }
            self.onEvent?(e)
        }
    }

    private var active: BaseLink { useDemo ? demo : real }

    func setDemo(_ on: Bool) {
        guard on != useDemo else { return }
        active.stopDiscovery()
        active.disconnect()
        useDemo = on
    }

    var hasBluetoothPermission: Bool { active.hasBluetoothPermission }
    var isSimulated: Bool { useDemo }
    func activate() { active.activate() }
    func startDiscovery() { active.startDiscovery() }
    func stopDiscovery() { active.stopDiscovery() }
    func connect(to id: String) { active.connect(to: id) }
    func disconnect() { active.disconnect() }
    func send(_ setting: BaseAlarmSetting) { active.send(setting) }
    func stopBeep() { active.stopBeep() }
}
