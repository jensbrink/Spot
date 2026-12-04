import SwiftUI

/// Colours from designvaerdier.json.
enum Hex {
    static let background: UInt32 = 0xFFFBF5
    static let card: UInt32 = 0xFFFFFF
    static let text: UInt32 = 0x1F2A44
    static let secondary: UInt32 = 0x5B6478
    static let iconOff: UInt32 = 0x8A91A0
    static let form: UInt32 = 0xFF6B4A
    static let formReached: UInt32 = 0xE8204E
    static let formStale: UInt32 = 0xC9CDD4
    static let formSearching: UInt32 = 0xFFB9A3
    static let aura: UInt32 = 0xFFE3D3
    static let auraReached: UInt32 = 0xFFD3DC
    static let ripples: UInt32 = 0xFFB9A3
    static let divider: UInt32 = 0xEFE9DE
    static let quietButton: UInt32 = 0xF0EBE2
    static let warning: UInt32 = 0xC4143C
    static let chartBaseline: UInt32 = 0xD9D4CB
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    init(_ c: RGBA) {
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }

    static let bg = Color(hex: Hex.background)
    static let ink = Color(hex: Hex.text)
    static let inkSecondary = Color(hex: Hex.secondary)
    static let iconOff = Color(hex: Hex.iconOff)
    static let divider = Color(hex: Hex.divider)
    static let quiet = Color(hex: Hex.quietButton)
    static let warning = Color(hex: Hex.warning)
    static let coral = Color(hex: Hex.form)
    static let reachedRed = Color(hex: Hex.formReached)
    static let staleGrey = Color(hex: Hex.formStale)
    static let dim = Color(hex: Hex.text, opacity: 0.35)
}

extension Font {
    /// Sora, bundled as static Regular (400) and SemiBold (600) instances.
    static func sora(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(weight == .semibold ? "Sora-SemiBold" : "Sora-Regular", fixedSize: size)
    }
}

extension Animation {
    /// CSS cubic-bezier(...) transition.
    static func css(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ duration: Double) -> Animation {
        .timingCurve(x1, y1, x2, y2, duration: duration)
    }

    /// Press effect on round buttons: transform .35s cubic-bezier(.3,1.6,.5,1)
    static let press = css(0.3, 1.6, 0.5, 1, 0.35)
    /// Bottom sheets: .45s cubic-bezier(.2,.9,.3,1)
    static let sheet = css(0.2, 0.9, 0.3, 1, 0.45)
    /// Alarm card: .5s cubic-bezier(.3,1.25,.5,1)
    static let alarmCard = css(0.3, 1.25, 0.5, 1, 0.5)
    /// Ring and target marks: .8s cubic-bezier(.3,1.5,.5,1)
    static let mark = css(0.3, 1.5, 0.5, 1, 0.8)
}

/// Shrinks a little while pressed, then springs back.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.press, value: configuration.isPressed)
    }
}

/// Dark, full-width primary button (54 pt high).
struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.sora(15, .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(Capsule().fill(Color.ink))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// Light capsule button used in settings ("Åbn", "Nulstil").
struct QuietButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.sora(14, .semibold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Capsule().fill(Color.quiet))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}
