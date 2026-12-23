import SwiftUI

/// Shown when the last 15 minutes have no data: after a drop, or simply because the
/// thermometer hasn't been used for a while. Calm, in the first-start language.
/// It makes no claims about the target: the app re-sends its cached target
/// (kept up to six hours) as soon as the base is back, and the main screen returns.
struct WaitingView: View {
    let store: ThermoStore
    let openSettings: () -> Void

    @State private var showGraph = false
    @Environment(\.openURL) private var openURL

    private var mode: WaitMode {
        switch store.bluetooth {
        case .poweredOff: return .bluetoothOff
        case .unauthorized, .unsupported: return .noPermission
        default: break
        }
        if store.probeSilent { return .probeSilent }
        if store.linkPhase == .connecting || store.linkPhase == .connected { return .connecting }
        return .waiting
    }

    private var baseName: String { store.savedBase?.name ?? "basen" }

    var body: some View {
        GeometryReader { geo in
            let field = min(342, geo.size.width - 48)
            VStack(spacing: 0) {
                WaitingField(mode: mode, size: field)
                Spacer(minLength: 12)
                textBlock
                Spacer(minLength: 12)
                bottom
                    .frame(height: 54)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .frame(width: geo.size.width)
        }
        .background(Color.bg.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button(action: openSettings) {
                GearIcon()
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.88))
            .padding(.trailing, 12)
            .accessibilityLabel("Indstillinger")
        }
        .overlay { graphSheet }
        .animation(.easeInOut(duration: 0.4), value: mode)
    }

    // MARK: Text

    private var textBlock: some View {
        VStack(spacing: 10) {
            Text(heading)
                .font(.sora(24, .semibold))
                .tracking(-0.24)
                .foregroundStyle(Color.ink)
            Text(bodyText)
                .font(.sora(15))
                .lineSpacing(22 - 15 * 1.26)
                .foregroundStyle(Color.inkSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 106, alignment: .top)
        .accessibilityElement(children: .combine)
    }

    private var heading: String {
        switch mode {
        case .waiting: return "Venter på \(baseName)"
        case .connecting: return "Forbinder"
        case .probeSilent: return "Basen er forbundet"
        case .bluetoothOff: return "Bluetooth er slået fra"
        case .noPermission: return "Appen kan ikke bruge Bluetooth"
        }
    }

    private var bodyText: String {
        switch mode {
        case .waiting:
            // After a while without finding it: the base may be off, or held by another phone.
            // An AiLink case switches off while the probe is in it.
            if store.baseKind.offWhenProbeDocked {
                return store.searchStage == 2
                    ? "Ligger sonden i basen? Så er basen slukket. Eller er den i brug af en anden?"
                    : "Appen forbinder af sig selv, når sonden er taget ud af basen."
            }
            return store.searchStage == 2
                ? "Er basen tændt? Eller er basen i brug af en anden?"
                : "Appen forbinder af sig selv, når basen er tændt og i nærheden."
        case .connecting: return "Henter målingerne fra \(baseName)."
        case .probeSilent:
            return store.baseKind.offWhenProbeDocked
                ? "Basen finder ingen sonde."
                : "Sonden sender ingen måling. Tag den ud af laderen."
        case .bluetoothOff: return "Slå Bluetooth til i Kontrolcenter. Appen forbinder af sig selv bagefter."
        case .noPermission: return "Giv appen adgang i iPhones indstillinger, så den kan finde basen."
        }
    }

    // MARK: Bottom

    @ViewBuilder private var bottom: some View {
        if mode == .noPermission {
            PrimaryButton(title: "Åbn indstillinger") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        } else {
            HStack {
                Spacer()
                // Only when there is something to show.
                if !store.history.points.isEmpty {
                    Button { showGraph = true } label: {
                        Text("Vis temperaturgraf")
                            .font(.sora(14, .semibold))
                            .foregroundStyle(Color.inkSecondary)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .transition(.opacity)
                }
            }
        }
    }

    // MARK: Graph

    /// The smallest of the usual windows that holds all saved readings (at most six hours).
    private var graphWindow: TimeInterval {
        let age = store.history.points.first.map { Date().timeIntervalSince($0.time) } ?? 0
        return SavedState.chartWindows.first { $0 >= age } ?? History.keep
    }

    private var graphSheet: some View {
        BottomSheet(isPresented: showGraph, onDismiss: { showGraph = false }) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TEMPERATURGRAF")
                    .font(.sora(12))
                    .tracking(12 * 0.18)
                    .foregroundStyle(Color.inkSecondary)
                Text(store.latest.map { "Sidst målt \(Format.clock($0.time))" } ?? baseName)
                    .font(.sora(20, .semibold))
                    .foregroundStyle(Color.ink)
                    .padding(.bottom, 24)
                // Always part of the sheet, so it slides with it.
                TimeSeriesView(store: store, fixedWindow: graphWindow, showsTarget: false)
                Button { showGraph = false } label: {
                    Text("Luk")
                        .font(.sora(15, .semibold))
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(Capsule().fill(Color.quiet))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .padding(.top, 20)
            }
        }
    }
}

private enum WaitMode {
    case waiting, connecting, probeSilent, bluetoothOff, noPermission

    var isWaiting: Bool { self == .waiting }
    var isBluetoothProblem: Bool { self == .bluetoothOff || self == .noPermission }
}

/// The coral dot with its small aura, breathing; soft search rings while waiting.
private struct WaitingField: View {
    let mode: WaitMode
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    var body: some View {
        let s = size / 342
        let grey = mode.isBluetoothProblem
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSince(start)
            let breath = reduceMotion ? 1 : pingPong(t / 3.4, 0.95, 1.0)
            ZStack {
                Canvas { g, _ in
                    drawRipples(&g, center: CGPoint(x: size / 2, y: size / 2), diameter: 300 * s,
                                time: t, opacity: 0.55, reduceMotion: reduceMotion)
                }
                .opacity(mode.isWaiting ? 1 : 0)
                .animation(.easeInOut(duration: 0.6), value: mode.isWaiting)

                BlobShape(radii: .auraStill)
                    .fill(Color(hex: Hex.aura))
                    .frame(width: 64 * s, height: 64 * s)
                    .scaleEffect(reduceMotion ? 1 : pingPong(t / 4.6, 1.04, 0.97))
                    .opacity(grey ? 0 : 1)
                    .animation(.easeInOut(duration: 0.6), value: grey)

                BlobShape(radii: .a)
                    .fill(grey ? Color.staleGrey : Color.coral)
                    .animation(.easeInOut(duration: 0.5), value: grey)
                    .frame(width: 24 * s, height: 24 * s)
                    .scaleEffect(breath)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
