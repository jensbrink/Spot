import Foundation

/// What the app remembers about one base.
struct BaseRecord: Codable, Equatable {
    var name: String
    var target: Double?
    var baseSound = true
    var lastUsed = Date()
    /// "Afslut måling" was chosen: wait, and start a fresh graph at the next reading.
    /// Optional, so state saved before this existed still loads.
    var cookEnded: Bool?
    /// nil: saved before other kinds existed, so a Temprobe.
    var kind: BaseKind?
}

/// Everything the app saves, apart from histories (one file per base).
/// `version` lets later builds convert old data instead of guessing.
struct SavedState: Codable, Equatable {
    static let currentVersion = 2

    var version = SavedState.currentVersion
    /// Known bases by id. Real bases have iPhone's UUIDs; demo bases short ids.
    var bases: [String: BaseRecord] = [:]
    var activeReal: String?
    var activeDemo: String?
    var demo = false

    // Shared by all bases
    var phoneSound = true
    var shortcuts = Shortcut.defaults
    var unit = TempUnit.celsius
    var keepAwake = true
    var lowBatteryLimit = 20
    var chartWindow: TimeInterval = 3600

    var activeBaseID: String? {
        get { demo ? activeDemo : activeReal }
        set { if demo { activeDemo = newValue } else { activeReal = newValue } }
    }

    static let chartWindows: [TimeInterval] = [1800, 3600, 3 * 3600, 6 * 3600]
}

/// Settings in UserDefaults, histories as files.
struct Storage {
    let defaults: UserDefaults
    let directory: URL

    static var standard: Storage {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Storage(defaults: .standard, directory: dir)
    }

    private static let stateKey = "tilstand"
    private static let v1Key = "indstillinger"

    func loadState() -> SavedState {
        if let data = defaults.data(forKey: Self.stateKey),
           let s = try? JSONDecoder().decode(SavedState.self, from: data) {
            return s
        }
        let migrated = migrateV1() ?? SavedState()
        save(migrated)
        return migrated
    }

    func save(_ s: SavedState) {
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Self.stateKey) }
    }

    // MARK: Histories

    private func historyURL(_ baseID: String) -> URL {
        let safe = baseID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return directory.appendingPathComponent("historik-\(safe).json")
    }

    func loadHistory(_ baseID: String) -> History {
        guard let data = try? Data(contentsOf: historyURL(baseID)),
              let h = try? JSONDecoder().decode(History.self, from: data) else { return History() }
        return h.normalized()
    }

    func saveHistory(_ h: History, _ baseID: String) {
        guard let data = try? JSONEncoder().encode(h) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: historyURL(baseID), options: .atomic)
    }

    func deleteHistory(_ baseID: String) {
        try? FileManager.default.removeItem(at: historyURL(baseID))
    }

    // MARK: Version 1 (one base, settings and history not tagged)

    private struct V1: Codable {
        var base: SavedBase?
        var target: Double?
        var phoneSound: Bool
        var baseSound: Bool
        var shortcuts: [Shortcut]
        var unit: TempUnit
        var keepAwake: Bool
        var lowBatteryLimit: Int
        var demo: Bool?
    }

    /// The first builds kept one base and one untagged history.
    /// A base with a short id came from the simulator and becomes demo state.
    private func migrateV1() -> SavedState? {
        guard let data = defaults.data(forKey: Self.v1Key),
              let old = try? JSONDecoder().decode(V1.self, from: data) else { return nil }
        var s = SavedState()
        s.phoneSound = old.phoneSound
        s.shortcuts = old.shortcuts.isEmpty ? Shortcut.defaults : old.shortcuts
        s.unit = old.unit
        s.keepAwake = old.keepAwake
        s.lowBatteryLimit = old.lowBatteryLimit
        s.demo = old.demo ?? false
        if let base = old.base {
            s.bases[base.id] = BaseRecord(name: base.name, target: old.target, baseSound: old.baseSound)
            if UUID(uuidString: base.id) != nil { s.activeReal = base.id } else { s.activeDemo = base.id }
            let oldHistory = directory.appendingPathComponent("historik.json")
            try? FileManager.default.moveItem(at: oldHistory, to: historyURL(base.id))
        }
        defaults.removeObject(forKey: Self.v1Key)
        return s
    }
}
