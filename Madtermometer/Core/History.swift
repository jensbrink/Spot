import Foundation

/// Received measurements. Gaps stay gaps: nothing is filled in.
struct History: Codable {
    private(set) var points: [Reading] = []

    /// Keep six hours, as in the specification.
    static let keep: TimeInterval = 6 * 3600
    /// The base sends about every 2 s. A longer silence is drawn as a break.
    static let gap: TimeInterval = 10

    mutating func append(_ r: Reading) {
        if let last = points.last, r.time <= last.time { return }
        points.append(r)
        let cutoff = r.time.addingTimeInterval(-Self.keep)
        if let first = points.first, first.time < cutoff {
            points.removeAll { $0.time < cutoff }
        }
    }

    var last: Reading? { points.last }

    /// Drops readings older than six hours (e.g. after the app was closed for a while).
    mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.keep)
        if let first = points.first, first.time < cutoff { points.removeAll { $0.time < cutoff } }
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

extension Array where Element == Reading {
    /// At most `count` points: the average of each equal time slice.
    /// Keeps a 6-hour graph (about 10,000 readings) light to draw.
    func thinned(to count: Int) -> [Reading] {
        guard self.count > count, count > 1, let a = first, let b = last else { return self }
        let span = b.time.timeIntervalSince(a.time)
        guard span > 0 else { return [b] }
        var buckets = [[Reading]](repeating: [], count: count)
        for r in self {
            let i = Swift.min(count - 1, Int(r.time.timeIntervalSince(a.time) / span * Double(count)))
            buckets[i].append(r)
        }
        var out = buckets.compactMap { bucket -> Reading? in
            guard let last = bucket.last else { return nil }
            let avg = bucket.map(\.internalC).reduce(0, +) / Double(bucket.count)
            return Reading(time: last.time, internalC: avg, ambientC: last.ambientC)
        }
        // Always end on the true newest value.
        out[out.count - 1] = b
        return out
    }
}
