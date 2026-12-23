import SwiftUI

/// Choosing a base. Same language as the main screen: the search rings are the field,
/// and every base that answers is a coral dot. Stronger signal: bigger and closer.
struct FirstStartView: View {
    let store: ThermoStore
    @Environment(\.openURL) private var openURL
    @State private var lastButton = "Fortsæt"

    var body: some View {
        GeometryReader { geo in
            let field = min(342, geo.size.width - 48)
            VStack(spacing: 0) {
                FirstStartField(store: store, size: field)
                Spacer(minLength: 12)
                textBlock
                Spacer(minLength: 12)
                PrimaryButton(title: buttonTitle ?? lastButton, action: primaryAction)
                    .opacity(buttonTitle == nil ? 0 : 1)
                    .allowsHitTesting(buttonTitle != nil)
                    .animation(.easeInOut(duration: 0.3), value: buttonTitle == nil)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .frame(width: geo.size.width)
        }
        .background(Color.bg.ignoresSafeArea())
        .onChange(of: buttonTitle) { _, new in if let new { lastButton = new } }
    }

    private var selectedName: String {
        store.discovered.first { $0.id == store.selectedBaseID }?.name ?? "basen"
    }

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
        .animation(nil, value: heading)
    }

    private var heading: String {
        switch store.setupStep {
        case .intro: return "Find din base"
        case .denied: return "Appen kan ikke bruge Bluetooth"
        case .bluetoothOff: return "Bluetooth er slået fra"
        case .searching:
            switch store.discovered.count {
            case 0: return "Søger efter din base"
            case 1: return "Vi fandt din base"
            default: return "Vælg din base"
            }
        case .connecting: return "Forbinder"
        case .failed: return "Basen kan ikke bruges"
        case .done: return "Basen er klar"
        }
    }

    private var bodyText: String {
        switch store.setupStep {
        case .intro:
            return "Appen bruger Bluetooth til at tale med termometerets base. iPhone spørger om lov i næste trin."
        case .denied:
            return "Giv appen adgang i iPhones indstillinger, så den kan finde basen."
        case .bluetoothOff:
            return "Slå Bluetooth til i Kontrolcenter. Appen fortsætter af sig selv."
        case .searching:
            switch store.discovered.count {
            case 0: return "Tænd basen, eller tag sonden ud af den. Hold den tæt på telefonen."
            case 1: return "\(selectedName) ligger tæt på. Er det den rigtige?"
            default:
                return "Vi fandt \(Format.count(store.discovered.count)). Den nærmeste er valgt. Tryk på en anden for at skifte."
            }
        case .connecting:
            return store.probeSilent
                ? "Basen svarer, men sonden sender ingen måling. Tag sonden ud af laderen."
                : "Vi tjekker, at \(selectedName) kan bruges."
        case .failed: return "\(selectedName) svarer ikke, som appen forventer. Prøv en anden base."
        case .done: return "Appen husker \(selectedName) og forbinder selv næste gang."
        }
    }

    private var buttonTitle: String? {
        switch store.setupStep {
        case .intro: return "Fortsæt"
        case .denied: return "Åbn indstillinger"
        case .bluetoothOff, .connecting: return nil
        case .searching:
            switch store.discovered.count {
            case 0: return nil
            case 1: return "Brug denne base"
            default: return "Brug \(selectedName)"
            }
        case .failed: return "Vælg en anden"
        case .done: return "Gå til termometeret"
        }
    }

    private func primaryAction() {
        switch store.setupStep {
        case .intro: store.continueFromIntro()
        case .denied:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .searching: store.useSelectedBase()
        case .failed: store.chooseAnother()
        case .done: store.finishSetup()
        case .bluetoothOff, .connecting: break
        }
    }
}

/// Rings, centre dot, aura and the found bases.
private struct FirstStartField: View {
    let store: ThermoStore
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    private var s: CGFloat { size / 342 }
    private var step: SetupStep { store.setupStep }

    var body: some View {
        let grey = step == .failed || step == .denied || step == .bluetoothOff
        let first = store.latest?.internalC ?? 21
        let doneD = 2 * (24 + 1.4 * min(100, max(0, first)))
        let centreD = CGFloat(step == .done ? doneD : (step == .connecting || grey) ? 24 : 12)
        let auraD = CGFloat(step == .done ? doneD + 64 : 64)
        let centreColor: Color = grey ? .staleGrey
            : (step == .connecting || step == .done) ? .coral : Color(hex: Hex.formSearching)
        let auraOn = step == .connecting || step == .done

        ZStack {
            TimelineView(.animation) { ctx in
                let t = ctx.date.timeIntervalSince(start)
                let breath = reduceMotion ? 1 : pingPong(t / 3.4, 0.95, 1.0)
                ZStack {
                    Canvas { g, _ in
                        drawRipples(&g, center: CGPoint(x: size / 2, y: size / 2), diameter: 300 * s,
                                    time: t, opacity: 1, reduceMotion: reduceMotion)
                    }
                    .opacity(step == .searching ? 1 : 0)
                    .animation(.easeInOut(duration: 0.5), value: step == .searching)

                    BlobShape(radii: .auraStill)
                        .fill(Color(hex: Hex.aura))
                        .frame(width: auraD * s, height: auraD * s)
                        .animation(.css(0.3, 1.3, 0.5, 1, 1.2), value: auraD)
                        .opacity(auraOn ? 1 : 0)
                        .animation(.easeInOut(duration: 0.6), value: auraOn)

                    BlobShape(radii: .a)
                        .fill(centreColor)
                        .animation(.easeInOut(duration: 0.5), value: centreColor)
                        .frame(width: centreD * s, height: centreD * s)
                        .animation(.css(0.3, 1.3, 0.5, 1, 1.2), value: centreD)
                        .scaleEffect(breath)
                }
            }

            Text(store.unit.label(first))
                .font(.sora(44 * s, .semibold))
                .tracking(-0.04 * 44 * s)
                .foregroundStyle(Color.ink)
                .padding(.leading, 8 * s)
                .opacity(step == .done ? 1 : 0)
                .animation(.easeInOut(duration: 0.6).delay(step == .done ? 0.4 : 0), value: step == .done)

            ForEach(Array(store.discovered.enumerated()), id: \.element.id) { i, base in
                baseDot(base, index: i)
            }
        }
        .frame(width: size, height: size)
        .animation(.css(0.3, 1.6, 0.5, 1, 0.5), value: store.discovered.count)
    }

    private static let angles: [Double] = [-45, 153.7, 45, -135, 100, -100, 0, 180, -160, 20]

    private func baseDot(_ base: DiscoveredBase, index: Int) -> some View {
        let selected = store.selectedBaseID == base.id
        let moving = step == .connecting && selected
        let shown = step == .searching || moving
        let angle = Self.angles[index % Self.angles.count] * .pi / 180
        let dist = 135 - 75 * base.strength
        let d = 22 + 18 * base.strength
        let pos = moving ? CGPoint(x: 171, y: 171)
            : CGPoint(x: 171 + cos(angle) * dist, y: 171 + sin(angle) * dist)
        let on = step == .searching && selected

        return Button { store.chooseBase(base.id) } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.ink, lineWidth: 2.5)
                    .frame(width: (d + 16) * s, height: (d + 16) * s)
                    .opacity(on ? 1 : 0)
                    .scaleEffect(on ? 1 : 0.7)
                    .animation(.css(0.3, 1.6, 0.5, 1, 0.4), value: on)
                BlobShape()
                    .fill(Color.coral)
                    .frame(width: (moving ? 24 : d) * s, height: (moving ? 24 : d) * s)
                    .animation(.easeInOut(duration: 0.9), value: moving)
            }
            .frame(width: 64, height: 64)
            .overlay(alignment: .top) {
                Text(base.name)
                    .font(.sora(13, on ? .semibold : .regular))
                    .foregroundStyle(Color.ink)
                    .fixedSize()
                    .offset(y: 62)
                    .opacity(step == .searching ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.2)
        .animation(.easeInOut(duration: 0.4), value: shown)
        .position(x: pos.x * s, y: pos.y * s)
        .animation(.css(0.3, 1.2, 0.5, 1, 0.9), value: moving)
        .allowsHitTesting(step == .searching)
        .transition(.scale(scale: 0.2).combined(with: .opacity))
        .accessibilityLabel(base.name)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}
