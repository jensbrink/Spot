import SwiftUI

/// Received internal temperatures for the chosen window (1 hour by default).
/// No scale; gaps are breaks. The target is a dotted line with its number above.
/// A long hold opens the window choices: 30 min, 1, 3 or 6 hours.
struct TimeSeriesView: View {
    let store: ThermoStore
    /// A set window without the choices (the waiting screen's graph).
    var fixedWindow: TimeInterval?
    /// The dotted target line. Off where the app can't vouch for the target.
    var showsTarget = true

    @State private var glide = WindowGlide()
    @State private var gliding = false
    @State private var choosing = false
    @State private var closeTask: Task<Void, Never>?
    @State private var openTick = 0

    /// y = 100 − 0.92 × degrees, as in the mockup (110 pt high, baseline at 100).
    static func y(_ c: Double) -> CGFloat { 100 - 0.92 * min(100, max(0, c)) }
    /// Half the line width: the newest and oldest points stay fully inside the frame.
    private static let inset: CGFloat = 2.5

    var body: some View {
        // Redraw every 5 s so the window slides; at full rate only while gliding.
        TimelineView(.animation(minimumInterval: gliding ? nil : 5)) { context in
            let window = fixedWindow ?? glide.tween.value(at: context.date.timeIntervalSinceReferenceDate)
            let end = max(context.date, store.latest?.time ?? context.date)
            let start = end.addingTimeInterval(-window)
            VStack(spacing: 6) {
                chart(start: start, end: end)
                    .frame(height: 110)
                    .contentShape(Rectangle())
                    .onTapGesture { if choosing { close() } }
                    .onLongPressGesture(minimumDuration: 0.5) { if fixedWindow == nil { open() } }
                ZStack {
                    HStack {
                        Text(Format.clock(start))
                        Spacer()
                        Text(Format.clock(end))
                    }
                    .font(.sora(12))
                    .foregroundStyle(Color.inkSecondary)
                    .opacity(choosing ? 0 : 1)
                    .accessibilityHidden(choosing)

                    choices
                        .opacity(choosing ? 1 : 0)
                        .scaleEffect(choosing ? 1 : 0.96)
                        .allowsHitTesting(choosing)
                        .accessibilityHidden(!choosing)
                }
                .frame(height: 28)
                .animation(.easeInOut(duration: 0.25), value: choosing)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: openTick)
        .onAppear { glide.jump(to: store.chartWindow) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Intern temperatur \(Self.title(fixedWindow ?? store.chartWindow))")
        .accessibilityAction(named: "Skift tidsrum") { if fixedWindow == nil { cycle() } }
    }

    // MARK: Window choices

    private var choices: some View {
        HStack(spacing: 0) {
            ForEach(SavedState.chartWindows, id: \.self) { w in
                let on = store.chartWindow == w
                Button { choose(w) } label: {
                    Text(Self.short(w))
                        .font(.sora(12, .semibold))
                        .foregroundStyle(on ? Color.white : Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(Capsule().fill(on ? Color.ink : Color.ink.opacity(0)))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(Self.title(w))
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.quiet))
    }

    private func open() {
        openTick += 1
        choosing = true
        scheduleClose()
    }

    private func close() {
        closeTask?.cancel()
        choosing = false
    }

    private func scheduleClose() {
        closeTask?.cancel()
        closeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { choosing = false }
        }
    }

    private func choose(_ w: TimeInterval) {
        close()
        guard w != store.chartWindow else { return }
        store.chartWindow = w
        glide.move(to: w)
        gliding = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            gliding = false
        }
        store.showPill("Viser \(Self.title(w))")
    }

    private func cycle() {
        let all = SavedState.chartWindows
        let i = all.firstIndex(of: store.chartWindow) ?? 1
        choose(all[(i + 1) % all.count])
    }

    static func short(_ w: TimeInterval) -> String {
        w < 3600 ? "\(Int(w / 60)) min" : "\(Int(w / 3600)) t"
    }

    static func title(_ w: TimeInterval) -> String {
        switch w {
        case ..<3600: return "de seneste \(Int(w / 60)) minutter"
        case 3600: return "den seneste time"
        default: return "de seneste \(Int(w / 3600)) timer"
        }
    }

    // MARK: Drawing

    private func chart(start: Date, end: Date) -> some View {
        let target = showsTarget ? store.target : nil
        let targetY = Self.y(target ?? 0)
        let segments = store.history.segments(from: start, to: end)
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                var base = Path()
                base.move(to: CGPoint(x: 0, y: 100))
                base.addLine(to: CGPoint(x: size.width, y: 100))
                ctx.stroke(base, with: .color(Color(hex: Hex.chartBaseline)), lineWidth: 1.5)

                let span = end.timeIntervalSince(start)
                let width = size.width - 2 * Self.inset
                for run in segments {
                    var line = Path()
                    // About one point per screen point keeps 6 hours light to draw.
                    for (i, p) in run.thinned(to: max(2, Int(size.width))).enumerated() {
                        let x = Self.inset + CGFloat(p.time.timeIntervalSince(start) / span) * width
                        let pt = CGPoint(x: x, y: Self.y(p.internalC))
                        if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                    }
                    if run.count == 1, let p = line.currentPoint { line.addLine(to: p) }
                    ctx.stroke(line, with: .color(.coral),
                               style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
            }

            // Target: dotted line and its number, moving with the ring's spring.
            ZStack(alignment: .topLeading) {
                Text(target.map { store.unit.label($0) } ?? "")
                    .font(.sora(15, .semibold))
                    .foregroundStyle(Color.ink)
                    .frame(height: 16)
                    .offset(y: -20)
                DottedLine()
                    .stroke(Color.ink, style: StrokeStyle(lineWidth: 1.5, dash: [2, 5]))
                    .frame(height: 1.5)
                    .offset(y: -0.75)
            }
            .offset(y: target == nil ? 100 : targetY)
            .opacity(target == nil ? 0 : 1)
            .animation(store.dragging ? nil : .mark, value: targetY)
            .animation(.easeInOut(duration: 0.3), value: target == nil)
        }
    }
}

/// The shown window length, gliding between choices.
final class WindowGlide {
    private(set) var tween = Tween(3600, duration: 0.6, curve: .easeInOut)

    func jump(to w: TimeInterval) {
        tween.set(w, at: Date().timeIntervalSinceReferenceDate, animated: false)
    }

    func move(to w: TimeInterval) {
        tween.set(w, at: Date().timeIntervalSinceReferenceDate)
    }
}

private struct DottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}
