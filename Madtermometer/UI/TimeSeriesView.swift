import SwiftUI

/// The cook's temperatures over the chosen window (1 hour by default).
/// - A gentle curve through 15-second averages; gaps are breaks.
/// - The target as a dotted line, or a quiet 50° (120 °F) reference when there's no target.
/// - Touch and drag to read any drawn point: its temperature and time.
/// - Tap the time labels to choose 30 min, 1, 3 or 6 hours.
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
    /// While a finger is on the graph: where, and the window frozen under it.
    @State private var scrub: Scrub?
    @State private var scrubTick = 0

    private struct Scrub: Equatable {
        /// The window's end, frozen while the finger is down.
        var end: Date
        /// The drawn point under the finger.
        var point: Reading?
    }

    /// y = 100 − 0.92 × degrees, as in the mockup (110 pt high, baseline at 100).
    static func y(_ c: Double) -> CGFloat { 100 - 0.92 * min(100, max(0, c)) }
    /// Half the line width: the newest and oldest points stay fully inside the frame.
    static let inset: CGFloat = 2.5

    private var window: TimeInterval { fixedWindow ?? store.chartWindow }

    var body: some View {
        // Redraw every 5 s so the window slides; at full rate only while gliding.
        TimelineView(.animation(minimumInterval: gliding ? nil : 5)) { context in
            let shown = fixedWindow ?? glide.tween.value(at: context.date.timeIntervalSinceReferenceDate)
            // The window stands still while a finger is on it.
            let end = scrub?.end ?? currentEnd(context.date)
            let start = end.addingTimeInterval(-shown)
            VStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        reference(dimmed: scrub != nil) // behind the curve
                        CurveCanvas(store: store, start: start, end: end)
                        targetMark(dimmed: scrub != nil)
                        if let scrub {
                            scrubLayer(scrub, start: start, end: end, width: geo.size.width)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(scrubGesture(width: geo.size.width, start: start, end: end))
                }
                .frame(height: 110)
                timeLabels(start: start, end: end)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: openTick)
        .sensoryFeedback(.selection, trigger: scrubTick)
        .onAppear { glide.jump(to: store.chartWindow) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Intern temperatur \(Self.title(window))")
    }

    private func currentEnd(_ now: Date) -> Date { max(now, store.latest?.time ?? now) }

    // MARK: Target and reference lines

    private var shownTarget: Double? { showsTarget ? store.target : nil }

    private func targetMark(dimmed: Bool) -> some View {
        let target = shownTarget
        return ZStack(alignment: .topLeading) {
            // Dotted line and its number, moving with the ring's spring.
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
        .offset(y: target == nil ? 100 : Self.y(target ?? 0))
        .opacity(target == nil ? 0 : dimmed ? 0.3 : 1)
        .animation(store.dragging ? nil : .mark, value: Self.y(target ?? 0))
        .animation(.easeInOut(duration: 0.3), value: target == nil)
    }

    /// Without a target: a quiet line at 50 °C (120 °F), so the curve can be read.
    private func reference(dimmed: Bool) -> some View {
        let refC = store.unit == .fahrenheit ? store.unit.toCelsius(120) : 50
        let target = shownTarget
        return ZStack(alignment: .topTrailing) {
            Text(store.unit.label(refC))
                .font(.sora(11))
                .foregroundStyle(Color.inkSecondary)
                .frame(height: 14)
                .offset(y: -15)
            Rectangle()
                .fill(Color(hex: Hex.chartBaseline))
                .frame(height: 1)
        }
        .offset(y: Self.y(refC) - 0.5)
        .opacity(target == nil ? (dimmed ? 0.3 : 1) : 0)
        .animation(.easeInOut(duration: 0.3), value: target == nil)
        .allowsHitTesting(false)
    }

    // MARK: Scrubbing

    private func scrubGesture(width: CGFloat, start: Date, end: Date) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if choosing { close() }
                var s = scrub ?? Scrub(end: end)
                let t = time(at: v.location.x, width: width, start: start, end: s.end)
                let runs = store.history.drawnRuns(from: start, to: s.end, latest: store.latest)
                let point = History.nearest(to: t, in: runs, from: start)
                // A notch each new minute: felt, but not a buzz at every 15-second point.
                let minute = { (r: Reading?) in r.map { Int($0.time.timeIntervalSince1970 / 60) } }
                if s.point != nil, minute(point) != minute(s.point) { scrubTick += 1 }
                s.point = point
                scrub = s
            }
            .onEnded { _ in
                withAnimation(.easeOut(duration: 0.2)) { scrub = nil }
            }
    }

    private func time(at x: CGFloat, width: CGFloat, start: Date, end: Date) -> Date {
        let f = Double((x - Self.inset) / (width - 2 * Self.inset))
        return start.addingTimeInterval(end.timeIntervalSince(start) * min(1, max(0, f)))
    }

    private func x(at t: Date, width: CGFloat, start: Date, end: Date) -> CGFloat {
        Self.inset + CGFloat(t.timeIntervalSince(start) / end.timeIntervalSince(start)) * (width - 2 * Self.inset)
    }

    /// A thin vertical line, a dot on the drawn point, and "54,3° · 18.47.30" above.
    @ViewBuilder
    private func scrubLayer(_ s: Scrub, start: Date, end: Date, width: CGFloat) -> some View {
        if let p = s.point {
            let cx = min(max(x(at: p.time, width: width, start: start, end: end), Self.inset), width - Self.inset)
            // A base that measures whole degrees gets whole degrees here too.
            let value = store.baseKind.wholeDegrees
                ? "\(Int(store.unit.display(p.internalC).rounded()))"
                : Self.oneDecimal(store.unit.display(p.internalC))
            let label = "\(value)° · \(Format.clockSeconds(p.time))"
            ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.ink.opacity(0.25))
                .frame(width: 1, height: 100)
                .position(x: cx, y: 50)
                Circle()
                    .fill(Color.coral)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                    .frame(width: 12, height: 12)
                    .position(x: cx, y: Self.y(p.internalC))
            Text(label)
                .font(.sora(13, .semibold))
                .foregroundStyle(Color.ink)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(Color.bg))
                .position(x: min(max(cx, 74), width - 74), y: -16)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    static func oneDecimal(_ v: Double) -> String {
        String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
    }

    // MARK: Window choices (tap the time labels)

    private func timeLabels(start: Date, end: Date) -> some View {
        ZStack {
            Button {
                if fixedWindow == nil { choosing ? close() : open() }
            } label: {
                HStack {
                    Text(Format.clock(start))
                    Spacer()
                    Text(Format.clock(end))
                }
                .font(.sora(12))
                .foregroundStyle(Color.inkSecondary)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(choosing ? 0 : 1)
            .accessibilityLabel(fixedWindow == nil ? "Tidsrum: \(Self.title(window)). Tryk for at skifte" : Self.title(window))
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
        closeTask?.cancel()
        closeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { choosing = false }
        }
    }

    private func close() {
        closeTask?.cancel()
        choosing = false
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
}

/// The baseline and the curve. Its own view, so moving a finger over the graph
/// only redraws the scrub marks, not the curve.
private struct CurveCanvas: View {
    let store: ThermoStore
    let start: Date
    let end: Date

    var body: some View {
        let runs = store.history.drawnRuns(from: start, to: end, latest: store.latest)
        Canvas { ctx, size in
            var base = Path()
            base.move(to: CGPoint(x: 0, y: 100))
            base.addLine(to: CGPoint(x: size.width, y: 100))
            ctx.stroke(base, with: .color(Color(hex: Hex.chartBaseline)), lineWidth: 1.5)

            let span = end.timeIntervalSince(start)
            guard span > 0 else { return }
            let width = Double(size.width - 2 * TimeSeriesView.inset)
            func x(_ t: Date) -> Double { Double(TimeSeriesView.inset) + t.timeIntervalSince(start) / span * width }

            for run in runs {
                let xs = run.map { x($0.time) }
                let ys = run.map { Double(TimeSeriesView.y($0.internalC)) }
                var line = Path()
                line.move(to: CGPoint(x: xs[0], y: ys[0]))
                if xs.count == 1 {
                    line.addLine(to: CGPoint(x: xs[0], y: ys[0]))
                } else {
                    for s in GentleCurve.segments(xs: xs, ys: ys) {
                        line.addCurve(to: CGPoint(x: s.to.x, y: s.to.y),
                                      control1: CGPoint(x: s.c1.x, y: s.c1.y),
                                      control2: CGPoint(x: s.c2.x, y: s.c2.y))
                    }
                }
                ctx.stroke(line, with: .color(.coral),
                           style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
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
