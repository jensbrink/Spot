import Foundation

/// The cook's temperatures in 15-second steps, kept for six hours.
///
/// Readings arrive about every 2 s; each is folded into the average of its
/// 15-second bucket (locked to the clock: :00, :15, :30, :45) as it arrives.
/// That is all the graph and the scrubbing need, the line stays calm, and a full
/// bucket never changes again. The big number and the alarm use the raw reading.
/// Gaps stay gaps: nothing is filled in.
struct History: Codable {
    /// One point per bucket, timed at the bucket's middle.
    private(set) var points: [Reading] = []
    /// The bucket still filling up (its start), and how many readings it holds.
    private var openStart: Double?
    private var openCount = 0
    private var openAmbientCount = 0
    /// 2 = buckets. Older files held raw readings and are converted on load.
    private var format: Int? = 2

    init() {}

    private enum CodingKeys: String, CodingKey {
        case points, openStart, openCount, openAmbientCount, format
    }

    /// Tolerant: files from earlier builds only have `points`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([Reading].self, forKey: .points)
        openStart = try c.decodeIfPresent(Double.self, forKey: .openStart)
        openCount = try c.decodeIfPresent(Int.self, forKey: .openCount) ?? 0
        openAmbientCount = try c.decodeIfPresent(Int.self, forKey: .openAmbientCount) ?? 0
        format = try c.decodeIfPresent(Int.self, forKey: .format)
    }

    static let bucket: TimeInterval = 15
    /// Keep six hours, as in the specification.
    static let keep: TimeInterval = 6 * 3600
    /// The line breaks when more than one bucket in a row is missing (over 30 s).
    static let gap: TimeInterval = 2 * bucket + 1

    static func bucketStart(_ t: Date) -> Double {
        (t.timeIntervalSince1970 / bucket).rounded(.down) * bucket
    }

    mutating func append(_ r: Reading) {
        let start = Self.bucketStart(r.time)
        // The bucket still filling up; derived from the last point if not recorded.
        let open = openStart ?? points.last.map { Self.bucketStart($0.time) }
        if let open, start == open, var p = points.last {
            openStart = open
            openCount = max(openCount, 1) + 1
            p.internalC += (r.internalC - p.internalC) / Double(openCount)
            if let a = r.ambientC {
                openAmbientCount += 1
                p.ambientC = (p.ambientC ?? a) + (a - (p.ambientC ?? a)) / Double(openAmbientCount)
            }
            points[points.count - 1] = p
            return
        }
        if let open, start < open { return } // Older than what we have.
        openStart = start
        openCount = 1
        openAmbientCount = r.ambientC == nil ? 0 : 1
        points.append(Reading(time: Date(timeIntervalSince1970: start + Self.bucket / 2),
                              internalC: r.internalC, ambientC: r.ambientC))
        trim(now: r.time)
    }

    var last: Reading? { points.last }

    /// Drops points older than six hours (e.g. after the app was closed for a while).
    mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.keep)
        if let first = points.first, first.time < cutoff { points.removeAll { $0.time < cutoff } }
    }

    /// Converts a history saved by earlier builds (raw readings every ~2 s).
    func normalized() -> History {
        guard format != 2 else { return self }
        var h = History()
        for p in points { h.append(p) }
        return h
    }

    /// Rise in °C per minute over the last ~3 minutes (least squares).
    /// Needs at least 20 seconds of data; otherwise 0.
    func risePerMinute(now: Date, window: TimeInterval = 180) -> Double {
        let from = now.addingTimeInterval(-window)
        let recent = points.filter { $0.time >= from }
        guard recent.count >= 3,
              let a = recent.first, let b = recent.last,
              b.time.timeIntervalSince(a.time) >= 20 else { return 0 }
        let t0 = a.time.timeIntervalSince1970
        let xs = recent.map { ($0.time.timeIntervalSince1970 - t0) / 60 }
        let ys = recent.map(\.internalC)
        let n = Double(recent.count)
        let mx = xs.reduce(0, +) / n
        let my = ys.reduce(0, +) / n
        var num = 0.0, den = 0.0
        for i in xs.indices {
            num += (xs[i] - mx) * (ys[i] - my)
            den += (xs[i] - mx) * (xs[i] - mx)
        }
        return den > 0 ? num / den : 0
    }

    /// Points inside the window, split into runs wherever there is a gap.
    /// The point just before the window is included, so a line runs to the left edge.
    func segments(from start: Date, to end: Date) -> [[Reading]] {
        var result: [[Reading]] = []
        var run: [Reading] = []
        var prev: Reading?
        let first = max(0, (points.firstIndex { $0.time >= start } ?? points.count) - 1)
        for p in points[first...] where p.time <= end {
            if let q = prev, p.time.timeIntervalSince(q.time) > Self.gap {
                if !run.isEmpty { result.append(run) }
                run = []
            }
            run.append(p)
            prev = p
        }
        if !run.isEmpty { result.append(run) }
        return result
    }
}

extension History {
    /// Exactly what the graph draws: runs of 15-second points in the window (plus the one
    /// just before it), the last run ending at the newest raw reading. Curve and scrubbing
    /// both use this, so every drawn point can be scrubbed and nothing else can.
    func drawnRuns(from start: Date, to end: Date, latest: Reading?) -> [[Reading]] {
        var runs = segments(from: start, to: end)
        if let r = latest, var run = runs.last, let last = run.last,
           r.time > last.time, r.time <= end, r.time.timeIntervalSince(last.time) <= Self.gap {
            run.append(r)
            runs[runs.count - 1] = run
        }
        return runs
    }

    /// The drawn point closest in time to `t`, among those inside the window.
    static func nearest(to t: Date, in runs: [[Reading]], from start: Date) -> Reading? {
        let points = runs.joined().filter { $0.time >= start }
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(points[lo - 1].time.timeIntervalSince(t)) <= abs(points[lo].time.timeIntervalSince(t)) {
            return points[lo - 1]
        }
        return points[lo]
    }
}

/// A gentle curve through points without overshoot (monotone cubic, Fritsch–Carlson):
/// it never bulges above or below the measured values, so no fake peaks.
enum GentleCurve {
    struct Segment: Equatable {
        var to: (x: Double, y: Double)
        var c1: (x: Double, y: Double)
        var c2: (x: Double, y: Double)

        static func == (a: Segment, b: Segment) -> Bool {
            a.to == b.to && a.c1 == b.c1 && a.c2 == b.c2
        }
    }

    /// Cubic segments from the first point onward. `xs` must increase.
    static func segments(xs: [Double], ys: [Double]) -> [Segment] {
        let n = xs.count
        guard n >= 2 else { return [] }
        var h = [Double](), d = [Double]()
        for i in 0..<(n - 1) {
            h.append(xs[i + 1] - xs[i])
            d.append(h[i] > 0 ? (ys[i + 1] - ys[i]) / h[i] : 0)
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) where d[i - 1] * d[i] > 0 {
                let w1: Double = 2 * h[i] + h[i - 1]
                let w2: Double = h[i] + 2 * h[i - 1]
                let denominator: Double = w1 / d[i - 1] + w2 / d[i]
                m[i] = (w1 + w2) / denominator
            }
        }
        var out: [Segment] = []
        for i in 0..<(n - 1) {
            let third: Double = h[i] / 3
            let c1x: Double = xs[i] + third
            let c1y: Double = ys[i] + m[i] * third
            let c2x: Double = xs[i + 1] - third
            let c2y: Double = ys[i + 1] - m[i + 1] * third
            out.append(Segment(to: (x: xs[i + 1], y: ys[i + 1]), c1: (x: c1x, y: c1y), c2: (x: c2x, y: c2y)))
        }
        return out
    }
}
