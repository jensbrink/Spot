import Foundation

/// The protocol of AiLink probe cases (sold with the "AIBBQ" app, made by ElinkThings).
/// Source: ElinkThings' public SDK on pub.dev (packages `ailink` and `ailink_food_probe`),
/// checked against a real case (BT24_…, CID 0x0055).
///
/// - Advert: manufacturer data holds CID(2) VID(2) PID(2) MAC(6, reversed).
/// - Service FFE0. FFE1: app writes A7 frames. FFE2: case notifies A7 frames.
///   FFE3: A6 frames both ways (handshake, version, time).
/// - Handshake: both sides send 16 random bytes (A6 11 23 …) and answer with them
///   TEA-encrypted (A6 11 24 …). Until then the case stays silent.
/// - A7 payloads are XOR-scrambled with the case's MAC and CID.
/// - The case pushes a status (payload 0x02) about twice a second, temperatures in
///   whole degrees. It switches Bluetooth off when the probe goes back in.
enum AiLink {
    static let service = "FFE0"
    static let write = "FFE1"
    static let notify = "FFE2"
    static let writeAndNotify = "FFE3"

    /// CIDs of the probe cases this app understands (case, case with screen).
    static let caseCIDs: [[UInt8]] = [[0x00, 0x55], [0x00, 0x62]]

    struct Advert: Equatable {
        var cid: [UInt8]
        /// As sent over the air (least significant byte first); the scramble key.
        var mac: [UInt8]
    }

    /// Finds the AiLink block in manufacturer data. iOS gives the bytes with the
    /// 2-byte company id first; some scanners strip it, so both offsets are tried.
    static func advert(_ data: [UInt8]) -> Advert? {
        for offset in [2, 0] where data.count >= offset + 12 {
            let cid = Array(data[offset..<offset + 2])
            if caseCIDs.contains(cid) {
                return Advert(cid: cid, mac: Array(data[offset + 6..<offset + 12]))
            }
        }
        return nil
    }

    // MARK: Crypto

    private static let key: [UInt32] = [0x41694C69, 0x6E6B8008, 0x61C322DA, 0x1E407215]

    private static func teaBlock(_ a: UInt32, _ b: UInt32) -> (UInt32, UInt32) {
        var v0 = a, v1 = b, sum: UInt32 = 0
        for _ in 0..<32 {
            sum &+= 0x9E3779B9
            v0 &+= ((v1 << 4) &+ key[0]) ^ (v1 &+ sum) ^ ((v1 >> 5) &+ key[1])
            v1 &+= ((v0 << 4) &+ key[2]) ^ (v0 &+ sum) ^ ((v0 >> 5) &+ key[3])
        }
        return (v0, v1)
    }

    /// TEA over 16 bytes (two little-endian blocks), as the vendor library does.
    static func tea16(_ data: [UInt8]) -> [UInt8] {
        precondition(data.count >= 16)
        func word(_ i: Int) -> UInt32 {
            UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24
        }
        let (a, b) = teaBlock(word(0), word(4))
        let (c, d) = teaBlock(word(8), word(12))
        return [a, b, c, d].flatMap { w in (0..<4).map { UInt8(truncatingIfNeeded: w >> (8 * $0)) } }
    }

    /// The A7 scramble. Its own inverse.
    static func scramble(_ payload: [UInt8], cid: [UInt8], mac: [UInt8]) -> [UInt8] {
        let c = cid.map { $0 == 0 ? 1 : $0 }
        return payload.enumerated().map { i, b in b ^ mac[i % 6] ^ c[i & 1] }
    }

    // MARK: Frames to the case

    private static func sum(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        bytes.reduce(0) { $0 &+ $1 }
    }

    static func handshake(_ cmd: UInt8, _ data16: [UInt8]) -> [UInt8] {
        let body: [UInt8] = [0x11, cmd] + data16
        return [0xA6] + body + [sum(body[...])]
    }

    static func a6(_ payload: [UInt8]) -> [UInt8] {
        let body = [UInt8(payload.count)] + payload
        return [0xA6] + body + [sum(body[...]), 0x6A]
    }

    static func a7(_ payload: [UInt8], cid: [UInt8], mac: [UInt8]) -> [UInt8] {
        let body = cid + [UInt8(payload.count)] + scramble(payload, cid: cid, mac: mac)
        return [0xA7] + body + [sum(body[...]), 0x7A]
    }

    static let versionQuery = a6([0x46])

    static func syncTime(_ date: Date = Date(), calendar: Calendar = .current) -> [UInt8] {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: date)
        // Weekday: 1 = Monday … 7 = Sunday.
        let weekday = ((c.weekday ?? 1) + 5) % 7 + 1
        return a6([0x37, UInt8((c.year ?? 2000) - 2000), UInt8(c.month ?? 1), UInt8(c.day ?? 1),
                   UInt8(c.hour ?? 0), UInt8(c.minute ?? 0), UInt8(c.second ?? 0), UInt8(weekday)])
    }

    // MARK: Frames from the case

    struct ProbeStatus: Equatable {
        /// nil when the case reports no value.
        var foodC: Double?
        var ambientC: Double?
        var battery: Int
    }

    struct CaseStatus: Equatable {
        var caseBattery: Int
        var caseCharging: Bool
        var probes: [ProbeStatus]
    }

    enum Frame: Equatable {
        /// The case's own handshake challenge: answer with `handshake(0x24, tea16(…))`.
        case challenge([UInt8])
        /// The case's answer to our challenge.
        case answer([UInt8])
        case status(CaseStatus)
        case timeRequest
        case version(String)
        case other
        case invalid
    }

    static func decode(_ f: [UInt8], cid: [UInt8], mac: [UInt8]) -> Frame {
        guard f.count >= 4 else { return .invalid }
        if f[0] == 0xA6, f[1] == 0x11, f.count >= 20, f[2] == 0x23 || f[2] == 0x24 {
            let data = Array(f[3..<19])
            return f[2] == 0x23 ? .challenge(data) : .answer(data)
        }
        // Checksum covers everything between the start byte and the checksum itself.
        guard sum(f[1..<f.count - 2]) == f[f.count - 2] else { return .invalid }
        if f[0] == 0xA6, f.last == 0x6A {
            let n = Int(f[1])
            guard f.count >= n + 4, n > 0 else { return .invalid }
            let p = Array(f[2..<2 + n])
            switch p[0] {
            case 0x38 where p.count > 1 && p[1] == 0x01: return .timeRequest
            case 0x46: return .version(String(decoding: p.dropFirst(2), as: UTF8.self))
            default: return .other
            }
        }
        if f[0] == 0xA7, f.last == 0x7A {
            let n = Int(f[3])
            guard f.count >= n + 6, n > 0 else { return .invalid }
            let p = scramble(Array(f[4..<4 + n]), cid: Array(f[1..<3]), mac: mac)
            if p[0] == 0x02, let s = status(p) { return .status(s) }
            return .other
        }
        return .invalid
    }

    /// Payload 0x02: [02, version, supported, connected, case battery|charging<<7, unit,
    /// 3 unknown] then 15 bytes per probe: [number, MAC(6), food(2), ambient(2),
    /// battery|charging<<7, inserted, 2 unknown].
    static func status(_ p: [UInt8]) -> CaseStatus? {
        guard p.count >= 9 else { return nil }
        var probes: [ProbeStatus] = []
        for i in 0..<Int(p[3]) {
            let o = 9 + i * 15
            guard p.count >= o + 13 else { break }
            probes.append(ProbeStatus(foodC: temperature(p[o + 7], p[o + 8]),
                                      ambientC: temperature(p[o + 9], p[o + 10]),
                                      battery: min(100, Int(p[o + 11] & 0x7F))))
        }
        return CaseStatus(caseBattery: min(100, Int(p[4] & 0x7F)), caseCharging: p[4] & 0x80 != 0,
                          probes: probes)
    }

    /// Two bytes: unit (bit 7: °F), sign (bit 6), then 14 bits of whole degrees.
    /// FF FF means "no value".
    static func temperature(_ hi: UInt8, _ lo: UInt8) -> Double? {
        if hi == 0xFF && lo == 0xFF { return nil }
        var v = Double(Int(hi & 0x3F) << 8 | Int(lo))
        if hi & 0x40 != 0 { v = -v }
        if hi & 0x80 != 0 { v = (v - 32) * 5 / 9 }
        return v
    }
}

extension AiLink {
    /// Rebuilds frames that arrive split over several notifications (small Bluetooth
    /// packets), and splits several frames that arrive together.
    struct Assembler {
        private var buffer: [UInt8] = []

        mutating func add(_ bytes: [UInt8]) -> [[UInt8]] {
            buffer += bytes
            var frames: [[UInt8]] = []
            while let first = buffer.first {
                guard first == 0xA6 || first == 0xA7 else {
                    buffer.removeFirst() // Not a frame start: skip.
                    continue
                }
                guard let size = Self.size(buffer) else { break }
                guard buffer.count >= size else { break }
                frames.append(Array(buffer[0..<size]))
                buffer.removeFirst(size)
            }
            if buffer.count > 512 { buffer = [] }
            return frames
        }

        /// Total frame length once enough of the header is in.
        static func size(_ b: [UInt8]) -> Int? {
            if b[0] == 0xA6 {
                guard b.count >= 3 else { return nil }
                if b[1] == 0x11, b[2] == 0x23 || b[2] == 0x24 { return 20 } // handshake: no end byte
                return Int(b[1]) + 4
            }
            guard b.count >= 4 else { return nil }
            return Int(b[3]) + 6
        }
    }
}
