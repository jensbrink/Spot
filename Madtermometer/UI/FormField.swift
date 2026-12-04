import SwiftUI

/// What the field should look like right now. Mirrors `renderVals()` in hovedskaerm.html.
struct FieldGoal {
    var blobD: Double
    var auraD: Double
    var blobColor: RGBA
    var auraColor: RGBA
    var auraOpacity: Double
    var rippleOpacity: Double
    var numberOpacity: Double
    var numberColor: RGBA
    var staleOpacity: Double
    var ringD: Double
    var ringColor: RGBA
    var markOpacity: Double
    var frozen: Bool

    @MainActor
    init(store: ThermoStore) {
        let phase = store.phase
        let hasValue = store.showsValue
        let grey = phase == .stale
        let reached = store.targetReached
        let searching = phase == .searching
        let btBlocked = phase == .bluetoothOff || phase == .noPermission
        let cur = min(100, max(0, store.latest?.internalC ?? 0))
        let liveD = (24 + 1.4 * cur) * 2

        blobD = hasValue ? liveD : searching ? 12 : 24
        auraD = hasValue ? min(liveD + 64, 342) : searching ? 300 : 64
        blobColor = RGBA(hex: grey || btBlocked ? Hex.formStale
                         : searching ? Hex.formSearching
                         : reached ? Hex.formReached : Hex.form)
        auraColor = RGBA(hex: reached ? Hex.auraReached : Hex.aura)
        auraOpacity = (hasValue && !grey) || phase == .connecting ? 1 : 0
        rippleOpacity = searching || grey ? 1 : 0
        numberOpacity = hasValue ? 1 : 0
        numberColor = RGBA(hex: grey ? Hex.secondary : reached ? 0xFFFFFF : Hex.text)
        staleOpacity = grey ? 1 : 0
        ringD = 2 * (24 + 1.4 * (store.target ?? 0))
        ringColor = RGBA(hex: reached && !grey ? 0xFFFFFF : Hex.text)
        markOpacity = store.target == nil ? 0 : 1
        frozen = btBlocked || phase == .frozen || grey
    }
}

/// Holds every transition of the field, like the CSS transitions in the mockup.
final class FieldAnimator {
    let clock = MotionClock()
    var blobD = Tween(12, duration: 1.4, curve: .grow)
    var auraD = Tween(300, duration: 1.6, curve: .grow)
    var ringD = Tween(48, duration: 0.8, curve: .springy)
    var blobColor = ColorTween(RGBA(hex: Hex.formSearching), duration: 0.8)
    var auraColor = ColorTween(RGBA(hex: Hex.aura), duration: 0.6)
    var auraOpacity = Tween(0, duration: 0.8, curve: .ease)
    var rippleOpacity = Tween(1, duration: 0.5, curve: .ease)
    var numberOpacity = Tween(0, duration: 0.5, curve: .ease)
    var numberColor = ColorTween(RGBA(hex: Hex.text), duration: 0.5)
    var staleOpacity = Tween(0, duration: 0.6, curve: .ease)
    var ringColor = ColorTween(RGBA(hex: Hex.text), duration: 0.4)
    var markOpacity = Tween(0, duration: 0.3, curve: .ease)
    /// Ripples run on their own clock; they never freeze.
    private(set) var rippleTime: Double = 0
    private var lastNow: Double?

    func update(_ g: FieldGoal, now: Double, dragging: Bool, breathRate: Double) {
        let dt = min(0.1, max(0, now - (lastNow ?? now)))
        lastNow = now
        rippleTime += dt
        clock.goalRate = breathRate
        clock.tick(now: now, frozen: g.frozen)
        blobD.set(g.blobD, at: now)
        auraD.set(g.auraD, at: now)
        ringD.set(g.ringD, at: now, animated: !dragging)
        blobColor.set(g.blobColor, at: now)
        auraColor.set(g.auraColor, at: now)
        auraOpacity.set(g.auraOpacity, at: now)
        rippleOpacity.set(g.rippleOpacity, at: now)
        numberOpacity.set(g.numberOpacity, at: now)
        numberColor.set(g.numberColor, at: now)
        staleOpacity.set(g.staleOpacity, at: now)
        ringColor.set(g.ringColor, at: now)
        markOpacity.set(g.markOpacity, at: now)
    }
}

/// Two rings spreading out from the middle: lys-ripple 3.2s cubic-bezier(.2,.6,.3,1).
func drawRipples(_ ctx: inout GraphicsContext, center: CGPoint, diameter: CGFloat,
                 time: Double, opacity: Double, reduceMotion: Bool, lineWidth: CGFloat = 2) {
    guard opacity > 0.001 else { return }
    let color = Color(hex: Hex.ripples)
    let curve = CubicBezier(x1: 0.2, y1: 0.6, x2: 0.3, y2: 1)
    let rings: [(scale: Double, alpha: Double)]
    if reduceMotion {
        rings = [(0.5, 0.5), (1, 0.3)]
    } else {
        rings = [0.0, 1.6].map { offset in
            let p = ((time + offset) / 3.2).truncatingRemainder(dividingBy: 1)
            let scale = 0.06 + 0.94 * curve.value(p)
            let alpha = p < 0.12 ? 0.9 * curve.value(p / 0.12) : 0.9 * (1 - curve.value((p - 0.12) / 0.88))
            return (scale, alpha)
        }
    }
    for ring in rings {
        let d = diameter * ring.scale - lineWidth
        let rect = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        ctx.stroke(Path(ellipseIn: rect), with: .color(color.opacity(ring.alpha * opacity)),
                   lineWidth: lineWidth * ring.scale)
    }
}

/// The main screen's field: ripples, aura, form, ring, number and target label.
struct FormField: View {
    let store: ThermoStore
    let size: CGFloat
    let openSystemSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animator = FieldAnimator()
    @State private var dragMode: DragMode?
    @State private var dragTick = 0
    @State private var lastStatus = ""
    @State private var lastNumber = ""

    private enum DragMode { case ring, create(activated: Bool), ignore }

    private var s: CGFloat { size / 342 }

    var body: some View {
        let goal = FieldGoal(store: store)
        ZStack {
            TimelineView(.animation) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                let _ = animator.update(goal, now: now, dragging: store.dragging, breathRate: store.breathRate)
                ZStack {
                    canvas(now: now)
                    overlays(now: now)
                }
            }
            statusBlock
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(dragGesture, including: isBlocked ? .subviews : .all)
        .sensoryFeedback(.selection, trigger: dragTick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Intern temperatur")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Skub op eller ned for at ændre målet")
        .accessibilityAdjustableAction { direction in
            let step = store.unit.stepC
            let current = store.target ?? store.latest?.internalC ?? 50
            store.setTarget(store.unit.snap(current + (direction == .increment ? step : -step)))
        }
        .onChange(of: statusText) { _, new in if !new.isEmpty { lastStatus = new } }
        .onChange(of: numberText) { _, new in if !new.isEmpty { lastNumber = new } }
        .onAppear {
            lastStatus = statusText
            lastNumber = numberText
        }
    }

    // MARK: Drawing

    private var isBlocked: Bool { store.phase == .bluetoothOff || store.phase == .noPermission }

    private func canvas(now: Double) -> some View {
        Canvas { ctx, _ in
            let a = animator
            let c = CGPoint(x: size / 2, y: size / 2)
            let clock = a.clock
            let still = reduceMotion

            drawRipples(&ctx, center: c, diameter: 300 * s, time: a.rippleTime,
                        opacity: a.rippleOpacity.value(at: now), reduceMotion: still)

            // Aura: 4.6 s breath, spins backwards in 55 s, morphs in reverse over 11 s.
            let auraAlpha = a.auraOpacity.value(at: now)
            if auraAlpha > 0.001 {
                let path = blobPath(center: c, diameter: a.auraD.value(at: now) * s,
                                    radii: still ? .a : clock.auraRadii,
                                    rotation: still ? 0 : clock.auraAngle,
                                    scale: still ? 1 : clock.auraScale)
                ctx.fill(path, with: .color(Color(a.auraColor.value(at: now)).opacity(auraAlpha)))
            }

            // Form: breathes 95–100 %, spins once in 40 s, morphs over 9 s.
            let form = blobPath(center: c, diameter: a.blobD.value(at: now) * s,
                                radii: still ? .a : clock.formRadii,
                                rotation: still ? 0 : clock.formAngle,
                                scale: still ? 1 : clock.formScale)
            ctx.fill(form, with: .color(Color(a.blobColor.value(at: now))))

            // Ring: the target on the same scale. Border is inside its box (2.5 pt).
            let markAlpha = a.markOpacity.value(at: now)
            if markAlpha > 0.001 {
                let lw = 2.5 * s
                let d = a.ringD.value(at: now) * s - lw
                let rect = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
                ctx.stroke(Path(ellipseIn: rect),
                           with: .color(Color(a.ringColor.value(at: now)).opacity(markAlpha)), lineWidth: lw)
            }
        }
        .allowsHitTesting(false)
    }

    private func overlays(now: Double) -> some View {
        let a = animator
        let ringR = a.ringD.value(at: now) / 2 * s
        return ZStack {
            // The big number, with the stale time just under it.
            Text(numberText.isEmpty ? lastNumber : numberText)
                .font(.sora(76 * s, .semibold))
                .tracking(-0.04 * 76 * s)
                .foregroundStyle(Color(a.numberColor.value(at: now)))
                .padding(.leading, 14 * s)
                .opacity(a.numberOpacity.value(at: now))
                .overlay(alignment: .bottom) {
                    Text("Sidst målt \(Format.clock(store.latest?.time ?? Date()))")
                        .font(.sora(12, .semibold))
                        .foregroundStyle(Color.ink)
                        .fixedSize()
                        // Sora's line box is 1.26 em; the mockup's is 1 em. 4 pt under it.
                        .alignmentGuide(.bottom) { $0[.top] }
                        .offset(y: 4 - 0.13 * 76 * s)
                        .opacity(a.staleOpacity.value(at: now))
                }
            // Target above the top of the ring.
            Text(store.target.map { store.unit.label($0) } ?? "")
                .font(.sora(15, .semibold))
                .foregroundStyle(Color.ink)
                .fixedSize()
                .offset(y: -ringR - 20)
                .opacity(a.markOpacity.value(at: now))
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }

    /// Status text and the Bluetooth button, 214 pt down in the field.
    private var statusBlock: some View {
        let blocked = isBlocked
        return VStack(spacing: 12) {
            Text(statusText.isEmpty ? lastStatus : statusText)
                .font(.sora(14))
                .foregroundStyle(Color.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(minHeight: 18)
                .opacity(statusText.isEmpty ? 0 : 1)
                .animation(.easeInOut(duration: 0.8), value: statusText.isEmpty)
            Button(action: openSystemSettings) {
                Text("Åbn indstillinger")
                    .font(.sora(14, .semibold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .opacity(blocked ? 1 : 0)
            .allowsHitTesting(blocked)
            .animation(.easeInOut(duration: 0.5), value: blocked)
        }
        .frame(width: size)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 214 * s)
        .accessibilityElement(children: .contain)
    }

    // MARK: Text

    private var numberText: String {
        guard store.showsValue, let r = store.latest else { return "" }
        return store.unit.label(r.internalC)
    }

    private var statusText: String {
        switch store.phase {
        case .bluetoothOff: return "Bluetooth er slået fra"
        case .noPermission: return "Appen kan ikke bruge Bluetooth"
        case .searching:
            return store.searchStage == 2 ? "Søger stadig. Er basen tændt?"
                : store.searchStage == 1 ? "Søger efter basen" : ""
        case .connecting:
            return store.waitingForValidReading ? "Ingen måling fra sonden. Tag den ud af laderen." : ""
        default: return ""
        }
    }

    private var accessibilityValue: String {
        var parts: [String] = []
        if store.showsValue, let r = store.latest {
            parts.append(store.unit.label(r.internalC))
            if store.phase == .stale { parts.append("sidst målt \(Format.clock(r.time))") }
        } else {
            parts.append(statusText.isEmpty ? "Ingen måling" : statusText)
        }
        if let t = store.target { parts.append("mål \(store.unit.label(t))") }
        return parts.joined(separator: ", ")
    }

    // MARK: Setting a target by dragging

    /// The target moves only when the user takes hold of the ring.
    /// Without a target, a new one is pulled out from the middle of the form.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let center = CGPoint(x: size / 2, y: size / 2)
                if dragMode == nil {
                    let r0 = hypot(v.startLocation.x - center.x, v.startLocation.y - center.y) / s
                    if let t = store.target, abs(r0 - (24 + 1.4 * t)) <= 22 {
                        dragMode = .ring
                    } else if store.target == nil {
                        let formR = store.showsValue ? 24 + 1.4 * (store.latest?.internalC ?? 0) : 30
                        dragMode = r0 <= max(formR, 30) ? .create(activated: false) : .ignore
                    } else {
                        dragMode = .ignore
                    }
                }
                guard let mode = dragMode else { return }
                switch mode {
                case .ring:
                    apply(v.location, center: center)
                case .create(let activated):
                    if activated || hypot(v.translation.width, v.translation.height) > 10 {
                        dragMode = .create(activated: true)
                        apply(v.location, center: center)
                    }
                case .ignore:
                    break
                }
            }
            .onEnded { _ in
                if let mode = dragMode {
                    switch mode {
                    case .ring, .create(activated: true): store.endDrag()
                    default: break
                    }
                }
                dragMode = nil
            }
    }

    private func apply(_ p: CGPoint, center: CGPoint) {
        let r = hypot(p.x - center.x, p.y - center.y) / s
        let before = store.target
        store.dragTarget(to: (r - 24) / 1.4)
        if store.target != before { dragTick += 1 }
    }
}
