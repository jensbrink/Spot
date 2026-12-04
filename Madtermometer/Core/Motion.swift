import Foundation

/// CSS-style cubic-bezier timing curve. Supports overshoot (y outside 0...1).
struct CubicBezier {
    let x1, y1, x2, y2: Double

    static let ease = CubicBezier(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1)
    static let easeInOut = CubicBezier(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
    static let linear = CubicBezier(x1: 0, y1: 0, x2: 1, y2: 1)
    /// Size changes of form and aura: cubic-bezier(.3,1.3,.5,1)
    static let grow = CubicBezier(x1: 0.3, y1: 1.3, x2: 0.5, y2: 1)
    /// Ring and target marks: cubic-bezier(.3,1.5,.5,1)
    static let springy = CubicBezier(x1: 0.3, y1: 1.5, x2: 0.5, y2: 1)

    private func coord(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }

    func value(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        // Solve x(t) = x by bisection (x is monotonic for valid curves).
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<24 {
            let cx = coord(t, x1, x2)
            if abs(cx - x) < 1e-5 { break }
            if cx < x { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        return coord(t, y1, y2)
    }
}

/// A value that moves to new targets like a CSS transition.
struct Tween {
    private(set) var from: Double
    private(set) var to: Double
    private var start: Double = 0
    var duration: Double
    var curve: CubicBezier

    init(_ value: Double, duration: Double, curve: CubicBezier) {
        from = value
        to = value
        self.duration = duration
        self.curve = curve
    }

    func value(at now: Double) -> Double {
        guard duration > 0 else { return to }
        let p = (now - start) / duration
        if p >= 1 { return to }
        if p <= 0 { return from }
        return from + (to - from) * curve.value(p)
    }

    /// Starts a transition from wherever the value is right now.
    mutating func set(_ target: Double, at now: Double, animated: Bool = true) {
        guard target != to || !animated else { return }
        from = animated ? value(at: now) : target
        to = target
        start = now
    }
}

/// RGBA colour in 0...1, so colour transitions can be tweened like numbers.
struct RGBA: Equatable {
    var r, g, b, a: Double

    init(hex: UInt32, alpha: Double = 1) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
        a = alpha
    }

    init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    func mix(_ other: RGBA, _ t: Double) -> RGBA {
        RGBA(r: r + (other.r - r) * t, g: g + (other.g - g) * t,
             b: b + (other.b - b) * t, a: a + (other.a - a) * t)
    }
}

struct ColorTween {
    private var from: RGBA
    private(set) var to: RGBA
    private var start: Double = 0
    let duration: Double
    let curve: CubicBezier

    init(_ color: RGBA, duration: Double, curve: CubicBezier = .ease) {
        from = color
        to = color
        self.duration = duration
        self.curve = curve
    }

    func value(at now: Double) -> RGBA {
        let p = (now - start) / duration
        if p >= 1 { return to }
        if p <= 0 { return from }
        return from.mix(to, curve.value(p))
    }

    mutating func set(_ target: RGBA, at now: Double) {
        guard target != to else { return }
        from = value(at: now)
        to = target
        start = now
    }
}

/// The CSS border-radius shape the designer uses for the soft form:
/// four corners, each with a horizontal and vertical radius in percent.
struct BlobRadii: Equatable {
    /// top-left, top-right, bottom-right, bottom-left (horizontal)
    var h: [Double]
    /// top-left, top-right, bottom-right, bottom-left (vertical)
    var v: [Double]

    static let a = BlobRadii(h: [46, 54, 53, 47], v: [52, 46, 54, 48])
    static let b = BlobRadii(h: [54, 46, 47, 53], v: [46, 54, 47, 53])
    static let c = BlobRadii(h: [49, 51, 55, 45], v: [54, 48, 52, 46])
    /// Static aura shape in first start.
    static let auraStill = BlobRadii(h: [53, 47, 48, 52], v: [47, 53, 52, 48])

    func mix(_ o: BlobRadii, _ t: Double) -> BlobRadii {
        BlobRadii(h: zip(h, o.h).map { $0 + ($1 - $0) * t },
                  v: zip(v, o.v).map { $0 + ($1 - $0) * t })
    }

    /// Keyframes 0% a, 33% b, 66% c, 100% a with ease-in-out per segment.
    static func morph(_ progress: Double) -> BlobRadii {
        let p = progress - floor(progress)
        let stops: [(Double, BlobRadii)] = [(0, .a), (1.0 / 3, .b), (2.0 / 3, .c), (1, .a)]
        for i in 0..<3 where p <= stops[i + 1].0 {
            let local = (p - stops[i].0) / (stops[i + 1].0 - stops[i].0)
            return stops[i].1.mix(stops[i + 1].1, CubicBezier.easeInOut.value(local))
        }
        return .a
    }
}

/// Keyframes 0%,100% = a and 50% = b, ease-in-out per half.
func pingPong(_ phase: Double, _ a: Double, _ b: Double) -> Double {
    let p = phase - floor(phase)
    let half = p < 0.5 ? p * 2 : (1 - p) * 2
    return a + (b - a) * CubicBezier.easeInOut.value(half)
}

/// Drives breathing, spinning and morphing. Time only advances while not frozen,
/// so a freeze stops everything mid-breath. Breathing tempo glides to its goal.
final class MotionClock {
    private var last: Double?
    /// Running time (seconds) used for spin and morph.
    private(set) var time: Double = 0
    /// Breath phases in cycles.
    private(set) var formPhase: Double = 0
    private(set) var auraPhase: Double = 0
    /// Playback rate: 1 means a 3.4 s breath.
    private(set) var rate: Double = 1
    var goalRate: Double = 1

    /// Seconds for the rate to get most of the way to its goal (spec: 10–15 s).
    static let glideTimeConstant = 4.0

    func tick(now: Double, frozen: Bool) {
        defer { last = now }
        guard let last else { return }
        let dt = min(max(now - last, 0), 0.1)
        let k = 1 - exp(-dt / Self.glideTimeConstant)
        rate += (goalRate - rate) * k
        guard !frozen else { return }
        time += dt
        formPhase += dt * rate / 3.4
        auraPhase += dt * rate / 4.6
    }

    /// Form scale 0.95–1.0. The largest size is the true value.
    var formScale: Double { pingPong(formPhase, 0.95, 1.0) }
    var auraScale: Double { pingPong(auraPhase, 1.04, 0.97) }
    var formAngle: Double { time / 40 * 360 }
    var auraAngle: Double { -time / 55 * 360 }
    var formRadii: BlobRadii { BlobRadii.morph(time / 9) }
    /// The aura morphs in reverse.
    var auraRadii: BlobRadii { BlobRadii.morph(1 - (time / 11 - floor(time / 11))) }
}

enum Breath {
    /// seconds = max(2, 6 / (1 + rise per minute)); falling counts as 0.
    static func seconds(risePerMinute: Double) -> Double {
        max(2, 6 / (1 + max(0, risePerMinute)))
    }

    static func playbackRate(risePerMinute: Double) -> Double {
        3.4 / seconds(risePerMinute: risePerMinute)
    }
}
