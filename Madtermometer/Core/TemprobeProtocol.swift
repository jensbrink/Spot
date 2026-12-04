import Foundation

/// The Temprobe BBQB1 base protocol, from temprobe-protocol.md
/// (tested against the user's base with Temprobe app 1.38).
/// Pure functions only, so it can be tested without Bluetooth.
enum Temprobe {
    // Short UUIDs. The base advertises FFE0 but talks on FFF0.
    static let advertisedService = "FFE0"
    static let service = "FFF0"
    /// Notify: battery replies, command echoes, alarm cleared (0x25).
    static let status = "FFF1"
    /// Notify: legacy target replies. Subscribed like the original app; not used.
    static let legacy = "FFF3"
    /// Write: commands.
    static let command = "FFF4"
    /// Notify: temperatures about every 2 s.
    static let temperatures = "FFF5"
    static let baseName = "BBQB1"

    /// Internal and ambient channel numbers of the first probe.
    static let internalChannel: UInt8 = 1
    static let ambientChannel: UInt8 = 2

    // MARK: Frames from the base

    enum Frame: Equatable {
        /// Sent once after subscribing. Not a reading.
        case placeholder
        /// First probe. `nil` means no reading (0xFFF6).
        case temperatures(internalC: Double?, ambientC: Double?)
        case battery(base: Int, probe: Int)
        /// A command echo / status reply: opcode and the full frame.
        case echo(opcode: UInt8, frame: [UInt8])
        /// 25 00 00 00 00 00 00 25: alarm cleared (base button or our command).
        case alarmCleared
        case unknown
    }

    static func decode(characteristic: String, _ data: [UInt8]) -> Frame {
        if data == [1, 2, 3, 4, 5] { return .placeholder }
        switch characteristic.uppercased() {
        case temperatures:
            guard data.count == 8 || data.count == 16 else { return .unknown }
            return .temperatures(internalC: decodeTemp(data[0], data[1]),
                                 ambientC: decodeTemp(data[2], data[3]))
        case status:
            guard data.count == 8, data[0] == data[7] else { return .unknown }
            switch data[0] {
            case 0x24: return .battery(base: Int(data[1]), probe: Int(data[2]))
            case 0x25: return .alarmCleared
            default: return .echo(opcode: data[0], frame: data)
            }
        default:
            return .unknown
        }
    }

    /// Little endian, tenths of °C, sign-magnitude. 0xFFF6 = no reading.
    /// Negative values are limited to -10 °C, as in the original app.
    static func decodeTemp(_ lo: UInt8, _ hi: UInt8) -> Double? {
        let word = UInt16(lo) | (UInt16(hi) << 8)
        if word == 0xFFF6 { return nil }
        let magnitude = Double(word & 0x7FFF) / 10
        return word & 0x8000 != 0 ? max(-10, -magnitude) : magnitude
    }

    // MARK: Commands to the base (all written to FFF4)

    static func frame(_ opcode: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
        let body = Array((payload + [UInt8](repeating: 0, count: 6)).prefix(6))
        return [opcode] + body + [opcode]
    }

    /// Targets are whole Fahrenheit degrees, rounded half away from zero.
    static func fahrenheit(_ c: Double) -> Int {
        let f = c * 1.8 + 32
        return Int(f >= 0 ? (f + 0.5).rounded(.down) : (f - 0.5).rounded(.up))
    }

    /// 22 CC MM V1lo V1hi 00 00 22. No target: MM = 0. Maximum: MM = 1.
    static func target(channel: UInt8, maximumC: Double?) -> [UInt8] {
        guard let c = maximumC else { return frame(0x22, [channel, 0]) }
        let f = UInt16(clamping: max(0, fahrenheit(c)))
        return frame(0x22, [channel, 1, UInt8(f & 0xFF), UInt8(f >> 8)])
    }

    /// 23 UU II: display unit on the base (0 = °C, 1 = °F), alarm repeat in minutes.
    static func unit(fahrenheit: Bool, repeatMinutes: UInt8 = 5) -> [UInt8] {
        frame(0x23, [fahrenheit ? 1 : 0, repeatMinutes])
    }

    /// 28 PP SS: cooking state of probe 1. The tested alarms all used it.
    static func cooking(_ on: Bool) -> [UInt8] { frame(0x28, [1, on ? 1 : 0]) }
    /// 26 PP: enable alarm for probe 1 (sent by the original app after a target).
    static let enableAlarm = frame(0x26, [1])
    static let clearAlarm = frame(0x25)
    static let batteryQuery = frame(0x24)

    /// Everything to send so the base holds the wanted state.
    /// Target sync is also what starts the temperature stream.
    static func sync(targetC: Double?, fahrenheitDisplay: Bool) -> [[UInt8]] {
        var out: [[UInt8]] = [
            target(channel: ambientChannel, maximumC: nil),
            unit(fahrenheit: fahrenheitDisplay),
            target(channel: internalChannel, maximumC: targetC),
        ]
        out += targetC == nil ? [cooking(false)] : [cooking(true), enableAlarm]
        out.append(batteryQuery)
        return out
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

/// Recent Bluetooth events, readable in Settings for troubleshooting on the phone.
@MainActor
final class DiagnosticsLog {
    static let shared = DiagnosticsLog()
    private(set) var lines: [String] = []
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    func add(_ text: String) {
        lines.append("\(formatter.string(from: Date()))  \(text)")
        if lines.count > 400 { lines.removeFirst(lines.count - 400) }
    }

    var text: String { lines.joined(separator: "\n") }
}
