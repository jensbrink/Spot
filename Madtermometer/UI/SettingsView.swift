import SwiftUI

/// One page, three levels: the base on top, then messages, then display.
struct SettingsView: View {
    let store: ThermoStore
    let simulator: SimulatedBase?
    let close: () -> Void
    let findBase: () -> Void

    @State private var confirmForget = false
    @State private var resetDone = false
    @State private var resetTask: Task<Void, Never>?
    @State private var pendingDemo: Bool?
    @State private var showLog = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    baseCard.padding(.top, 18)
                    messages.padding(.top, 32)
                    display.padding(.top, 32)
                    troubleshooting.padding(.top, 32)
                    if store.demoMode, let simulator {
                        SimulatorPanel(sim: simulator).padding(.top, 40)
                    }
                    Spacer(minLength: 32)
                    Text(footer)
                        .font(.sora(12))
                        .foregroundStyle(Color.inkSecondary)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.bg.ignoresSafeArea())
        .overlay(alignment: .leading) { edgeSwipe }
        .overlay { forgetSheet }
        .overlay { demoSheet }
        .sheet(isPresented: $showLog) { BluetoothLogView() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            Button(action: close) {
                Chevron()
                    .stroke(Color.ink, style: StrokeStyle(lineWidth: 2 * 22 / 24, lineCap: .round, lineJoin: .round))
                    .frame(width: 22, height: 22)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Tilbage til termometeret")
            Text("Indstillinger")
                .font(.sora(26, .semibold))
                .tracking(-0.52)
                .foregroundStyle(Color.ink)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(height: 44)
        .padding(.leading, -12)
    }

    /// Swipe from the left edge to go back.
    private var edgeSwipe: some View {
        Color.clear
            .frame(width: 20)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 10).onEnded { v in
                if v.translation.width > 70 { close() }
            })
    }

    // MARK: Base card

    private var live: Bool { store.savedBase != nil && store.linkPhase == .connected }

    private var baseCard: some View {
        let known = store.savedBase != nil
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                BreathingDot(live: live)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.savedBase?.name ?? "Ingen base valgt")
                        .font(.sora(20, .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(Color.ink)
                    Text(baseStatus)
                        .font(.sora(13))
                        .foregroundStyle(Color.inkSecondary)
                }
            }
            VStack(spacing: 10) {
                batteryRow("Sonde", store.batteries.probe)
                batteryRow("Base", store.batteries.base)
            }
            HStack {
                Spacer()
                Button(known ? "Glem base" : "Find base") {
                    if known { confirmForget = true } else { findBase() }
                }
                .font(.sora(14, .semibold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 4)
                .frame(height: 44)
                .buttonStyle(PressStyle())
            }
            .overlay(alignment: .top) { Rectangle().fill(Color.divider).frame(height: 1) }
        }
        .padding(.top, 18)
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white))
    }

    private var baseStatus: String {
        guard store.savedBase != nil else { return "Appen søger ikke efter en base" }
        if live { return "Forbundet" }
        if store.bluetooth == .poweredOff { return "Ikke forbundet. Bluetooth er slået fra." }
        return "Ikke forbundet. Appen søger."
    }

    private func batteryRow(_ name: String, _ level: Int?) -> some View {
        let shown = live ? level : nil
        let low = shown.map { $0 <= store.lowBatteryLimit } ?? false
        return HStack(spacing: 12) {
            Text(name)
                .font(.sora(13))
                .foregroundStyle(Color.inkSecondary)
                .frame(width: 50, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.divider)
                    Capsule()
                        .fill(low ? Color.reachedRed : Color.ink)
                        .frame(width: g.size.width * CGFloat(shown ?? 0) / 100)
                }
            }
            .frame(height: 6)
            .animation(.easeInOut(duration: 0.4), value: shown)
            Text(shown.map { (low ? "Lavt · " : "") + "\($0) %" } ?? "–")
                .font(.sora(13, .semibold))
                .foregroundStyle(low ? Color.warning : Color.ink)
                .frame(width: 86, alignment: .trailing)
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.map { "\(name) \($0) procent" + (low ? ", lavt" : "") } ?? "\(name), ukendt")
    }

    // MARK: Messages

    private var messages: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Beskeder")
            row(divider: true) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifikationer").font(.sora(15)).foregroundStyle(Color.ink)
                    Text(notificationText)
                        .font(.sora(13))
                        .foregroundStyle(store.notificationPermission == .denied ? Color.warning : Color.inkSecondary)
                }
                Spacer()
                switch store.notificationPermission {
                case .denied: QuietButton(title: "Åbn") { openSystemSettings() }
                case .notDetermined: QuietButton(title: "Tillad") { store.requestNotificationPermission() }
                case .allowed: EmptyView()
                }
            }
            row(divider: false) {
                Text("Advar om lavt batteri ved").font(.sora(15)).foregroundStyle(Color.ink)
                Spacer()
                HStack(spacing: 0) {
                    stepperButton("−", label: "Lavere grænse") {
                        store.lowBatteryLimit = max(5, store.lowBatteryLimit - 5)
                    }
                    Text("\(store.lowBatteryLimit) %")
                        .font(.sora(14, .semibold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44)
                        .monospacedDigit()
                    stepperButton("+", label: "Højere grænse") {
                        store.lowBatteryLimit = min(50, store.lowBatteryLimit + 5)
                    }
                }
                .background(Capsule().fill(Color.quiet))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Advar om lavt batteri ved")
                .accessibilityValue("\(store.lowBatteryLimit) procent")
                .accessibilityAdjustableAction { dir in
                    store.lowBatteryLimit = dir == .increment
                        ? min(50, store.lowBatteryLimit + 5) : max(5, store.lowBatteryLimit - 5)
                }
            }
        }
    }

    private var notificationText: String {
        switch store.notificationPermission {
        case .allowed: return "Tilladt"
        case .denied: return "Ikke tilladt"
        case .notDetermined: return "Ikke valgt endnu"
        }
    }

    private func stepperButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(symbol)
                .font(.sora(20))
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }

    // MARK: Display

    private var display: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Visning")
            row(divider: true) {
                Text("Enhed").font(.sora(15)).foregroundStyle(Color.ink)
                Spacer()
                UnitPicker(unit: Binding(get: { store.unit }, set: { store.unit = $0 }))
            }
            row(divider: true) {
                Text("Hold skærmen tændt").font(.sora(15)).foregroundStyle(Color.ink)
                Spacer()
                DesignSwitch(isOn: Binding(get: { store.keepAwake }, set: { store.keepAwake = $0 }),
                             label: "Hold skærmen tændt")
            }
            row(divider: false) {
                Text(resetDone ? "Genvejene er nulstillet" : "Genveje til mål")
                    .font(.sora(15))
                    .foregroundStyle(Color.ink)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer()
                QuietButton(title: "Nulstil") {
                    store.resetShortcuts()
                    resetDone = true
                    resetTask?.cancel()
                    resetTask = Task {
                        try? await Task.sleep(nanoseconds: 2_600_000_000)
                        if !Task.isCancelled { resetDone = false }
                    }
                }
            }
        }
    }

    private var footer: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        guard store.savedBase != nil, let firmware = store.firmware else { return "Version \(version)" }
        return "Version \(version) · Basens firmware \(firmware)"
    }

    // MARK: Troubleshooting

    private var troubleshooting: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Fejlsøgning")
            row(divider: true) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Demo uden base").font(.sora(15)).foregroundStyle(Color.ink)
                    Text("Prøv appen med en simuleret base")
                        .font(.sora(13))
                        .foregroundStyle(Color.inkSecondary)
                }
                Spacer()
                DesignSwitch(isOn: Binding(get: { store.demoMode }, set: { on in
                    if store.savedBase == nil { store.setDemoMode(on) } else { pendingDemo = on }
                }), label: "Demo uden base")
            }
            row(divider: false) {
                Text("Bluetooth-log").font(.sora(15)).foregroundStyle(Color.ink)
                Spacer()
                QuietButton(title: "Vis") { showLog = true }
            }
        }
    }

    private var demoSheet: some View {
        BottomSheet(isPresented: pendingDemo != nil, topPadding: 28, onDismiss: { pendingDemo = nil }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(pendingDemo == true ? "Skift til demo?" : "Brug den rigtige base?")
                    .font(.sora(22, .semibold))
                    .foregroundStyle(Color.ink)
                Text("Appen glemmer \(store.savedBase?.name ?? "basen"), og du vælger en base igen. Historikken bliver slettet.")
                    .font(.sora(15))
                    .lineSpacing(22 - 15 * 1.26)
                    .foregroundStyle(Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button { pendingDemo = nil } label: {
                        Text("Annullér")
                            .font(.sora(15, .semibold))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(Capsule().fill(Color.quiet))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    Button {
                        if let on = pendingDemo { store.setDemoMode(on) }
                        pendingDemo = nil
                    } label: {
                        Text("Skift")
                            .font(.sora(15, .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(Capsule().fill(Color.ink))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
                .padding(.top, 12)
            }
        }
    }

    // MARK: Building blocks

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.sora(17, .semibold))
            .foregroundStyle(Color.ink)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func row<Content: View>(divider: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) { content() }
            .frame(minHeight: 54)
            .overlay(alignment: .bottom) {
                if divider { Rectangle().fill(Color.divider).frame(height: 1) }
            }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    // MARK: Forget base

    private var forgetSheet: some View {
        BottomSheet(isPresented: confirmForget, topPadding: 28, onDismiss: { confirmForget = false }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Glem \(store.savedBase?.name ?? "basen")?")
                    .font(.sora(22, .semibold))
                    .foregroundStyle(Color.ink)
                Text("Appen holder op med at forbinde til basen, og dit mål slettes. Du vælger en base igen, næste gang du vil måle.")
                    .font(.sora(15))
                    .lineSpacing(22 - 15 * 1.26)
                    .foregroundStyle(Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button { confirmForget = false } label: {
                        Text("Annullér")
                            .font(.sora(15, .semibold))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(Capsule().fill(Color.quiet))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    Button {
                        confirmForget = false
                        store.forgetBase()
                    } label: {
                        Text("Glem base")
                            .font(.sora(15, .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(Capsule().fill(Color.ink))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
                .padding(.top, 12)
            }
        }
    }
}

/// Base status dot: breathes (88–100 %, 3.4 s) while connected, grey and still otherwise.
private struct BreathingDot: View {
    let live: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(paused: !live || reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSince(start)
            BlobShape()
                .fill(live ? Color.coral : Color.staleGrey)
                .animation(.easeInOut(duration: 0.5), value: live)
                .frame(width: 34, height: 34)
                .scaleEffect(live && !reduceMotion ? pingPong(t / 3.4, 0.88, 1.0) : 1)
        }
        .accessibilityHidden(true)
    }
}

/// °C / °F segmented control from the mockup.
private struct UnitPicker: View {
    @Binding var unit: TempUnit

    var body: some View {
        HStack(spacing: 0) {
            segment("°C", .celsius)
            segment("°F", .fahrenheit)
        }
        .padding(4)
        .frame(width: 132)
        .background(Capsule().fill(Color.quiet))
    }

    private func segment(_ title: String, _ value: TempUnit) -> some View {
        let on = unit == value
        return Button { unit = value } label: {
            Text(title)
                .font(.sora(14, .semibold))
                .foregroundStyle(on ? Color.white : Color.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(Capsule().fill(on ? Color.ink : Color.ink.opacity(0)))
                .contentShape(Capsule())
                .animation(.easeInOut(duration: 0.25), value: on)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(value == .celsius ? "Celsius" : "Fahrenheit")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// The mockup's own switch: 56 × 32 track, 20 pt knob.
private struct DesignSwitch: View {
    @Binding var isOn: Bool
    let label: String

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(isOn ? Color.ink : Color.ink.opacity(0))
                    .overlay(Capsule().strokeBorder(isOn ? Color.ink : Color.iconOff, lineWidth: 2))
                    .frame(width: 56, height: 32)
                Circle()
                    .fill(isOn ? Color.white : Color.iconOff)
                    .frame(width: 20, height: 20)
                    .offset(x: 6 + (isOn ? 24 : 0))
                    .animation(.css(0.3, 1.5, 0.5, 1, 0.35), value: isOn)
            }
            .animation(.easeInOut(duration: 0.25), value: isOn)
            .frame(width: 56, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Til" : "Fra")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Not part of the design: controls for the simulated base.
private struct SimulatorPanel: View {
    @Bindable var sim: SimulatedBase

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("SIMULERING")
                .font(.sora(12))
                .tracking(12 * 0.18)
                .foregroundStyle(Color.inkSecondary)
            Text("Appen bruger en simuleret base, indtil basens Bluetooth-protokol er lagt ind. Bluetooth til og fra og tilladelser er ægte.")
                .font(.sora(13))
                .foregroundStyle(Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                QuietButton(title: "Typisk start") { sim.playTypicalStart() }
                QuietButton(title: "Lang søgning") { sim.playLongSearch() }
            }
            if !sim.note.isEmpty {
                Text(sim.note).font(.sora(13)).foregroundStyle(Color.inkSecondary)
            }
            slider("Temperatur", value: $sim.temperature, range: 0...100, step: 1,
                   text: "\(Int(sim.temperature.rounded()))°")
            slider("Stigning", value: $sim.rise, range: 0...30, step: 0.25,
                   text: String(format: "%.2f° pr. minut", sim.rise).replacingOccurrences(of: ".", with: ","))
            slider("Sondens batteri", value: $sim.probeBattery, range: 0...100, step: 1,
                   text: "\(Int(sim.probeBattery)) %") { sim.batteriesChanged() }
            Toggle("Datastrøm", isOn: $sim.isStreaming)
            Toggle("Basen er tændt", isOn: $sim.isPoweredOn)
            HStack {
                QuietButton(title: "Tryk på basens knap") { sim.pressButton() }
                Spacer()
                Text(sim.isBeeping ? "Basen bipper" : "Basen er stille")
                    .font(.sora(13))
                    .foregroundStyle(sim.isBeeping ? Color.warning : Color.inkSecondary)
            }
        }
        .font(.sora(15))
        .foregroundStyle(Color.ink)
        .tint(Color.coral)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                        text: String, onEnd: @escaping () -> Void = {}) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.sora(15, .semibold))
                Spacer()
                Text(text).font(.sora(13)).foregroundStyle(Color.inkSecondary)
            }
            Slider(value: value, in: range, step: step, onEditingChanged: { editing in
                if !editing { onEnd() }
            })
        }
    }
}

/// Recent Bluetooth events, to share when something doesn't work.
private struct BluetoothLogView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "Ingen hændelser endnu." : text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .background(Color.bg)
            .onAppear { text = DiagnosticsLog.shared.text }
            .navigationTitle("Bluetooth-log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Luk") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: text)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Opdater") { text = DiagnosticsLog.shared.text }
                }
            }
        }
    }
}
