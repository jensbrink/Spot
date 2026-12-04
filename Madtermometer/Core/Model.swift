import Foundation

// MARK: - Measurements

/// One measurement from the base. Temperatures are always stored in °C.
struct Reading: Codable, Equatable {
    var time: Date
    var internalC: Double
    var ambientC: Double?
}

/// Battery levels in percent. `nil` means the base has not told us.
struct Batteries: Equatable {
    var probe: Int?
    var base: Int?
}

/// A base found while scanning during first start.
struct DiscoveredBase: Identifiable, Equatable {
    var id: String
    var name: String
    /// Signal strength, 0 (weak) to 1 (strong).
    var strength: Double
}

struct SavedBase: Codable, Equatable {
    var id: String
    var name: String
}

/// A target shortcut ("Genvej").
struct Shortcut: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var celsius: Double

    static let defaults: [Shortcut] = [
        Shortcut(name: "Rosa", celsius: 54),
        Shortcut(name: "Medium", celsius: 60),
        Shortcut(name: "Gris", celsius: 65),
        Shortcut(name: "Fjerkræ", celsius: 75),
    ]
}

// MARK: - Units and formatting

enum TempUnit: String, Codable, CaseIterable {
    case celsius, fahrenheit

    func display(_ c: Double) -> Double {
        self == .celsius ? c : c * 9 / 5 + 32
    }

    func toCelsius(_ value: Double) -> Double {
        self == .celsius ? value : (value - 32) * 5 / 9
    }

    /// Whole degrees in the chosen unit, e.g. "56°".
    func label(_ c: Double) -> String {
        "\(Int(display(c).rounded()))°"
    }

    /// Snaps a °C value to the nearest whole degree in this unit and returns °C.
    func snap(_ c: Double) -> Double {
        toCelsius(display(c).rounded())
    }

    /// One step (1 degree in this unit) expressed in °C.
    var stepC: Double { self == .celsius ? 1 : 5.0 / 9.0 }
}

enum Format {
    /// Danish clock format: 19.12
    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "da_DK")
        f.dateFormat = "HH.mm"
        return f.string(from: date)
    }

    static let countWords = ["", "én", "to", "tre", "fire", "fem", "seks", "syv", "otte", "ni", "ti"]

    static func count(_ n: Int) -> String {
        n < countWords.count ? countWords[n] : "\(n)"
    }
}

// MARK: - Connection

enum BluetoothAvailability: Equatable {
    case unknown          // Not asked yet / manager not created
    case unauthorized     // User said no
    case poweredOff
    case unsupported
    case poweredOn
}

/// Where the link to the saved base stands.
enum LinkPhase: Equatable {
    case idle             // No base chosen, or not started
    case searching        // Waiting for the base to show up
    case connecting       // Found, setting up
    case connected        // Ready, measurements may flow
    case incompatible     // Base did not answer as expected (first start)
}
