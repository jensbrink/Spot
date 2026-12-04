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
    /// Someone pressed the button on the base.
    case buttonPressed
}

/// What the app sends to the base: the target it should beep at, if any.
struct BaseAlarmSetting: Equatable {
    var targetC: Double?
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
