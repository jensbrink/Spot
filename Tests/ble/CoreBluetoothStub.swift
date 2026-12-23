// Minimal stand-in for Apple's CoreBluetooth, so BluetoothBase compiles and can be
// driven on Linux. Only what the app uses. Records calls for the tests.
@_exported import Foundation
import Dispatch

public enum CBManagerState: Int { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
public enum CBManagerAuthorization { case notDetermined, restricted, denied, allowedAlways }
public enum CBPeripheralState { case disconnected, connecting, connected, disconnecting }
public enum CBCharacteristicWriteType { case withResponse, withoutResponse }
public struct CBCharacteristicProperties: OptionSet {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let read = Self(rawValue: 2), writeWithoutResponse = Self(rawValue: 4)
    public static let write = Self(rawValue: 8), notify = Self(rawValue: 16), indicate = Self(rawValue: 32)
}
public let CBCentralManagerOptionRestoreIdentifierKey = "restore"
public let CBCentralManagerScanOptionAllowDuplicatesKey = "dups"
public let CBCentralManagerRestoredStatePeripheralsKey = "restored"
public let CBAdvertisementDataLocalNameKey = "name"
public let CBAdvertisementDataManufacturerDataKey = "maker"

public protocol CBCentralManagerDelegate: AnyObject {}
public protocol CBPeripheralDelegate: AnyObject {}

public struct CBUUID: Equatable {
    public let uuidString: String
    public init(string: String) { uuidString = string.uppercased() }
}

open class CBManager: NSObject {
    public static var authorization: CBManagerAuthorization = .allowedAlways
}

open class CBCentralManager: CBManager {
    public static var last: CBCentralManager?
    public var state: CBManagerState = .poweredOn
    public var isScanning = false
    public var known: [CBPeripheral] = []
    public var connects: [UUID] = []
    public init(delegate: CBCentralManagerDelegate?, queue: DispatchQueue?, options: [String: Any]? = nil) {
        super.init(); Self.last = self
    }
    public func scanForPeripherals(withServices: [CBUUID]?, options: [String: Any]? = nil) { isScanning = true }
    public func stopScan() { isScanning = false }
    public func retrievePeripherals(withIdentifiers ids: [UUID]) -> [CBPeripheral] {
        known.filter { ids.contains($0.identifier) }
    }
    public func connect(_ p: CBPeripheral, options: [String: Any]? = nil) { connects.append(p.identifier) }
    public func cancelPeripheralConnection(_ p: CBPeripheral) {}
}

open class CBAttribute: NSObject {
    public let uuid: CBUUID
    public init(uuid: CBUUID) { self.uuid = uuid }
}

open class CBCharacteristic: CBAttribute {
    public var properties: CBCharacteristicProperties
    public var value: Data?
    public var isNotifying = false
    public init(_ short: String, _ props: CBCharacteristicProperties) {
        properties = props; super.init(uuid: CBUUID(string: short))
    }
}

open class CBService: CBAttribute {
    public var characteristics: [CBCharacteristic]?
    public init(_ short: String, _ c: [CBCharacteristic]) { characteristics = c; super.init(uuid: CBUUID(string: short)) }
}

open class CBPeripheral: NSObject {
    public let identifier = UUID()
    public var name: String?
    public var state: CBPeripheralState = .disconnected
    public weak var delegate: CBPeripheralDelegate?
    public var services: [CBService]?
    public var discovered: [CBUUID] = []
    public var notifying: [String] = []
    public var writes: [(String, [UInt8], CBCharacteristicWriteType)] = []
    public override init() { super.init() }
    public func discoverServices(_ uuids: [CBUUID]?) { discovered += uuids ?? [] }
    public func discoverCharacteristics(_ uuids: [CBUUID]?, for s: CBService) {}
    public func setNotifyValue(_ on: Bool, for c: CBCharacteristic) { notifying.append(c.uuid.uuidString); c.isNotifying = on }
    public func writeValue(_ d: Data, for c: CBCharacteristic, type: CBCharacteristicWriteType) {
        writes.append((c.uuid.uuidString, [UInt8](d), type))
    }
}
