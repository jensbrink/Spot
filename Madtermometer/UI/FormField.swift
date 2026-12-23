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
        frozen = btBlocked || grey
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
    /// The ring "lifts" while held: 0 resting, 1 lifted.
    var lift = Tween(0, duration: 0.35, curve: .springy)
    /// Rubber-band pull toward the finger before the ring unlocks.
    var pullX = Tween(0, duration: 0.45, curve: .springy)
    var pullY = Tween(0, duration: 0.45, curve: .springy)
    /// Ripples run on their own clock; they never freeze.
    private(set) var rippleTime: Double = 0
    private var lastNow: Double?

    func update(_ g: FieldGoal, now: Double, dragging: Bool, breathRate: Double,
                lifted: Bool, pull: CGSize, holding: Bool) {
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
        lift.set(lifted ? 1 : 0, at: now)
        // Follows the finger directly while held; springs back when let go.
        pullX.set(pull.width, at: now, animated: !holding)
        pullY.set(pull.height, at: now, animated: !holding)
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
    @State private var grab: Grab = .none
    /// True while a finger is down. SwiftUI resets it on lift-off *and* when iOS
    /// cancels the touch, which `onEnded` doesn't report.
    @GestureState private var touching = false
    @State private var touchStart: CGPoint?
    @State private var holdTask: Task<Void, Never>?
    @State private var fingerAt: CGPoint = .zero
    @State private var pull: CGSize = .zero
    @State private var dragTick = 0
    @State private var unlockTick = 0
    @State private var releaseTick = 0
    @State private var lastStatus = ""
    @State private var lastNumber = ""
    @State private var lastNotice = ""
    @AppStorage("ringHintCount") private var hintCount = 0

    /// Hold this long before the target moves, so it only changes when meant.
    static let holdToUnlock: UInt64 = 500_000_000
    /// Moving further than this before the unlock cancels the grab.
    static let cancelDistance: CGFloat = 10

    private enum Kind { case ring, create }
    private enum Grab {
        case none, ignored
        case holding(Kind)
        case lifted(startRadius: CGFloat, startValue: Double)
    }

    private var s: CGFloat { size / 342 }
    private var center: CGPoint { CGPoint(x: size / 2, y: size / 2) }

    var body: some View {
        let goal = FieldGoal(store: store)
        let holding: Bool = { if case .holding = grab { return true } else { return false } }()
        let lifted: Bool = { if case .lifted = grab { return true } else { return false } }()
        ZStack {
            TimelineView(.animation) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                let _ = animator.update(goal, now: now, dragging: store.dragging, breathRate: store.breathRate,
                                        lifted: lifted, pull: pull, holding: holding)
                ZStack {
                    canvas(now: now)
                    overlays(now: now)
                }
            }
            statusBlock
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(grabGesture, including: isBlocked ? .subviews : .all)
        .onChange(of: touching) { _, down in if !down { finishTouch() } }
        .sensoryFeedback(.selection, trigger: dragTick)
        .sensoryFeedback(.impact(weight: .medium), trigger: unlockTick)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: releaseTick)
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
        .onChange(of: store.notice) { _, new in if let new { lastNotice = new } }
        .onAppear {
            lastStatus = statusText
            lastNumber = numberText
            lastNotice = store.notice ?? ""
        }
    }

    // MARK: Drawing

    private var isBlocked: Bool { store.phase == .bluetoothOff || store.phase == .noPermission }

    private func canvas(now: Double) -> some View {
        Canvas { ctx, _ in
            let a = animator
            let c = center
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

            // Ring: the target on the same scale. Border inside its box (2.5 pt);
            // when lifted it gets thicker and a little larger, outward.
            let markAlpha = a.markOpacity.value(at: now)
            if markAlpha > 0.001 {
                let lift = a.lift.value(at: now)
                let lw = CGFloat(2.5 + 2 * lift) * s
                let d = CGFloat(a.ringD.value(at: now) + 6 * lift) * s - lw
                let rc = CGPoint(x: c.x + CGFloat(a.pullX.value(at: now)),
                                 y: c.y + CGFloat(a.pullY.value(at: now)))
                let rect = CGRect(x: rc.x - d / 2, y: rc.y - d / 2, width: d, height: d)
                ctx.stroke(Path(ellipseIn: rect),
                           with: .color(Color(a.ringColor.value(at: now)).opacity(markAlpha)), lineWidth: lw)
            }
        }
        .allowsHitTesting(false)
    }

    private func overlays(now: Double) -> some View {
        let a = animator
        let lift = a.lift.value(at: now)
        let ringR = CGFloat(a.ringD.value(at: now) / 2 + 3 * lift) * s
        let pullX = CGFloat(a.pullX.value(at: now))
        let labelY: CGFloat = -ringR - 20 - CGFloat(3 * lift) + CGFloat(a.pullY.value(at: now))
        return ZStack {
            // The big number; when grey, the time of the last reading and the notice under it.
            Text(numberText.isEmpty ? lastNumber : numberText)
                .font(.sora(76 * s, .semibold))
                .tracking(-0.04 * 76 * s)
                .foregroundStyle(Color(a.numberColor.value(at: now)))
                .padding(.leading, 14 * s)
                .opacity(a.numberOpacity.value(at: now))
                .overlay(alignment: .bottom) {
                    VStack(spacing: 2) {
                        Text("Sidst målt \(Format.clock(store.latest?.time ?? Date()))")
                            .font(.sora(12, .semibold))
                            .foregroundStyle(Color.ink)
                        Text(lastNotice)
                            .font(.sora(12))
                            .foregroundStyle(Color.inkSecondary)
                            .multilineTextAlignment(.center)
                            .frame(width: 240 * s)
                            .opacity(store.notice == nil ? 0 : 1)
                            .animation(.easeInOut(duration: 0.6), value: store.notice == nil)
                    }
                    .fixedSize(horizontal: true, vertical: true)
                    // Sora's line box is 1.26 em; the mockup's is 1 em. 4 pt under it.
                    .alignmentGuide(.bottom) { $0[.top] }
                    .offset(y: 4 - 0.13 * 76 * s)
                    .opacity(a.staleOpacity.value(at: now))
                }
            // Target above the top of the ring; grows a little while the ring is lifted.
            Text(store.target.map { store.unit.label($0) } ?? "")
                .font(.sora(15, .semibold))
                .foregroundStyle(Color.ink)
                .fixedSize()
                .scaleEffect(CGFloat(1 + 0.15 * lift))
                .offset(x: pullX, y: labelY)
                .opacity(a.markOpacity.value(at: now))
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }

    /// Status text, the notice and the Bluetooth button, 214 pt down in the field.
    private var statusBlock: some View {
        let blocked = isBlocked
        let noticeHere = store.notice != nil && !store.showsValue
        return VStack(spacing: 6) {
            Text(statusText.isEmpty ? lastStatus : statusText)
                .font(.sora(14))
                .foregroundStyle(Color.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(minHeight: 18)
                .opacity(statusText.isEmpty ? 0 : 1)
                .animation(.easeInOut(duration: 0.8), value: statusText.isEmpty)
            Text(lastNotice)
                .font(.sora(12))
                .foregroundStyle(Color.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260 * s)
                .opacity(noticeHere ? 1 : 0)
                .animation(.easeInOut(duration: 0.6), value: noticeHere)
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
            .padding(.top, 6)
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
            return store.searchStage == 2
                ? (store.baseKind.offWhenProbeDocked ? "Søger stadig. Ligger sonden i basen?" : "Søger stadig. Er basen tændt?")
                : store.searchStage == 1 ? "Søger efter basen" : ""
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
        if let n = store.notice { parts.append(n) }
        return parts.joined(separator: ", ")
    }

    // MARK: Grabbing the ring

    /// Hold the ring for half a second: it lifts with a tap you can feel, then follows
    /// the finger. Moving away or letting go before that leaves the target alone.
    /// Without a target, the same hold in the middle of the form pulls a new one out.
    private var grabGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, down, _ in down = true }
            .onChanged { v in
                fingerAt = v.location
                // A new touch always starts clean, even if the last one was cancelled.
                if touchStart != v.startLocation {
                    finishTouch()
                    touchStart = v.startLocation
                }
                switch grab {
                case .none:
                    startHold(at: v.startLocation)
                case .holding:
                    let d = hypot(v.translation.width, v.translation.height)
                    if d > Self.cancelDistance {
                        cancelHold()
                    } else if d > 0 {
                        // Stuck, but alive: a few points of give toward the finger.
                        let k = min(4, d * 0.4) / d
                        pull = CGSize(width: v.translation.width * k, height: v.translation.height * k)
                    }
                case let .lifted(startRadius, startValue):
                    let r = hypot(v.location.x - center.x, v.location.y - center.y) / s
                    let before = store.target
                    store.dragTarget(to: startValue + Double(r - startRadius) / 1.4)
                    if store.target != before { dragTick += 1 }
                case .ignored:
                    break
                }
            }
            .onEnded { _ in
                if case let .holding(kind) = grab { tapped(kind) }
                if case .lifted = grab { releaseTick += 1 }
                finishTouch()
            }
    }

    /// Ends whatever the touch was doing: on lift-off, on cancel, or before a new touch.
    private func finishTouch() {
        holdTask?.cancel()
        if case .lifted = grab { store.endDrag() }
        grab = .none
        pull = .zero
        touchStart = nil
    }

    private func startHold(at p: CGPoint) {
        let r0 = hypot(p.x - center.x, p.y - center.y) / s
        let kind: Kind
        if let t = store.target, abs(Double(r0) - (24 + 1.4 * t)) <= 24 {
            kind = .ring
        } else if store.target == nil, Double(r0) <= max(formRadius, 30) {
            kind = .create
        } else {
            grab = .ignored
            return
        }
        grab = .holding(kind)
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.holdToUnlock)
            guard !Task.isCancelled, case .holding(let k) = grab else { return }
            unlock(k)
        }
    }

    private func cancelHold() {
        holdTask?.cancel()
        grab = .ignored
        pull = .zero
    }

    private func unlock(_ kind: Kind) {
        pull = .zero
        guard store.beginTargetDrag() else {
            grab = .ignored // The store explained why (no contact).
            return
        }
        // Start where the ring is (or at the edge of the form for a new target),
        // and move by how far the finger travels, so nothing jumps on unlock.
        let start = kind == .ring ? (store.target ?? 50)
            : store.unit.snap(store.showsValue ? (store.latest?.internalC ?? 50) : 50)
        store.dragTarget(to: start)
        let r0 = hypot(fingerAt.x - center.x, fingerAt.y - center.y) / s
        grab = .lifted(startRadius: r0, startValue: start)
        unlockTick += 1
    }

    /// A tap is not enough to change the target; say what is.
    private func tapped(_ kind: Kind) {
        if !store.canChangeTarget {
            store.refuseTargetChange()
        } else if hintCount < 3 {
            hintCount += 1
            store.showPill(kind == .ring ? "Hold på ringen for at flytte målet"
                                         : "Hold på formen for at sætte et mål")
        }
    }

    private var formRadius: Double {
        store.showsValue ? 24 + 1.4 * min(100, max(0, store.latest?.internalC ?? 0)) : 30
    }
}
