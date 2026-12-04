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
    func segments(from start: Date, to end: Date) -> [[Reading]] {
        var result: [[Reading]] = []
        var run: [Reading] = []
        var prev: Reading?
        for p in points where p.time >= start && p.time <= end {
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

/// Saves the history to disk so it survives a restart of the app.
enum HistoryStore {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("historik.json")
    }

    static func load() -> History {
        guard let data = try? Data(contentsOf: url),
              let h = try? JSONDecoder().decode(History.self, from: data) else { return History() }
        return h
    }

    static func save(_ h: History) {
        guard let data = try? JSONEncoder().encode(h) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
