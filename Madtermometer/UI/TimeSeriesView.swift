import SwiftUI

/// Received internal temperatures for the last hour. No scale; gaps are breaks.
/// The target is a dotted line with its number above, left-aligned.
struct TimeSeriesView: View {
    let store: ThermoStore
    static let window: TimeInterval = 3600

    /// y = 100 − 0.92 × degrees, as in the mockup (110 pt high, baseline at 100).
    static func y(_ c: Double) -> CGFloat { 100 - 0.92 * min(100, max(0, c)) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let end = max(context.date, store.latest?.time ?? context.date)
            let start = end.addingTimeInterval(-Self.window)
            VStack(spacing: 6) {
                chart(start: start, end: end)
                    .frame(height: 110)
                HStack {
                    Text(Format.clock(start))
                    Spacer()
                    Text(Format.clock(end))
                }
                .font(.sora(12))
                .foregroundStyle(Color.inkSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Intern temperatur den seneste time")
    }

    private func chart(start: Date, end: Date) -> some View {
        let targetY = Self.y(store.target ?? 0)
        let segments = store.history.segments(from: start, to: end)
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                var base = Path()
                base.move(to: CGPoint(x: 0, y: 100))
                base.addLine(to: CGPoint(x: size.width, y: 100))
                ctx.stroke(base, with: .color(Color(hex: Hex.chartBaseline)), lineWidth: 1.5)

                let span = end.timeIntervalSince(start)
                for run in segments {
                    var line = Path()
                    for (i, p) in run.enumerated() {
                        let x = CGFloat(p.time.timeIntervalSince(start) / span) * size.width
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
                Text(store.target.map { store.unit.label($0) } ?? "")
                    .font(.sora(15, .semibold))
                    .foregroundStyle(Color.ink)
                    .frame(height: 16)
                    .offset(y: -20)
                DottedLine()
                    .stroke(Color.ink, style: StrokeStyle(lineWidth: 1.5, dash: [2, 5]))
                    .frame(height: 1.5)
                    .offset(y: -0.75)
            }
            .offset(y: store.target == nil ? 100 : targetY)
            .opacity(store.target == nil ? 0 : 1)
            .animation(store.dragging ? nil : .mark, value: targetY)
            .animation(.easeInOut(duration: 0.3), value: store.target == nil)
        }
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
