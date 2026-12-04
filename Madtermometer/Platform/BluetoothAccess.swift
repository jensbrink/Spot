import CoreBluetooth

/// Owns a real `CBCentralManager` only to learn whether Bluetooth is on and allowed.
/// Used together with `SimulatedBase`.
@MainActor
final class BluetoothAccess: NSObject, CBCentralManagerDelegate {
    private var manager: CBCentralManager?
    var onChange: (@MainActor (BluetoothAvailability) -> Void)?

    static var hasPermission: Bool { CBManager.authorization == .allowedAlways }

    /// Creating the manager is what makes iPhone ask for permission.
    func activate() {
        if let manager {
            onChange?(Self.map(manager.state))
            return
        }
        manager = CBCentralManager(delegate: self, queue: .main)
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated { onChange?(Self.map(state)) }
    }

    nonisolated static func map(_ state: CBManagerState) -> BluetoothAvailability {
        switch state {
        case .poweredOn: return .poweredOn
        case .poweredOff: return .poweredOff
        case .unauthorized: return .unauthorized
        case .unsupported: return .unsupported
        default: return .unknown
        }
    }
}
