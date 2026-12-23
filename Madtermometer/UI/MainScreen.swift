import SwiftUI

/// The thermometer. Layout follows hovedskaerm.html: top bar, field (342),
/// four shortcuts and the time series, spread evenly down the screen.
struct MainScreen: View {
    let store: ThermoStore
    let openSettings: () -> Void

    @State private var editing: Int?
    @State private var confirmEnd = false
    @State private var lastPill = Pill(text: "")
    @Environment(\.openURL) private var openURL

    var body: some View {
        GeometryReader { geo in
            let field = min(342, geo.size.width - 48)
            VStack(spacing: 0) {
                topBar
                    .frame(height: 44)
                Spacer(minLength: 8)
                FormField(store: store, size: field, openSystemSettings: openSystemSettings)
                    .overlay(alignment: .bottom) { endCookLink.offset(y: 30) }
                Spacer(minLength: 8)
                shortcuts
                    .frame(width: field)
                Spacer(minLength: 8)
                TimeSeriesView(store: store)
                    .frame(width: field)
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .frame(width: geo.size.width)
            .overlay(alignment: .topLeading) { pillLine.padding(.top, 4 + 42) }
        }
        .background(Color.bg.ignoresSafeArea())
        .overlay { AlarmCard(store: store) }
        .overlay { EditShortcutSheet(store: store, editing: $editing) }
        .overlay { endCookSheet }
        .onChange(of: store.pill) { _, new in if let new { lastPill = new } }
        // A small "no" when the target can't change without contact.
        .sensoryFeedback(.warning, trigger: store.refusals)
    }

    // MARK: Top bar

    private var topBar: some View {
        let hasTarget = store.target != nil
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                soundButton(.phone, on: store.phoneSound, pending: false,
                            label: "Lyd på telefonen, når målet nås", action: { store.togglePhoneSound() })
                if store.baseHasAlarm {
                    soundButton(.base, on: store.baseSound, pending: store.baseSettingPending,
                                label: "Bip på basen, når målet nås", action: { store.toggleBaseSound() })
                }
            }
            .padding(.leading, -12)
            .opacity(hasTarget ? 1 : 0)
            .allowsHitTesting(hasTarget)
            .accessibilityHidden(!hasTarget)
            .animation(.easeInOut(duration: 0.3), value: hasTarget)

            Spacer()

            Text(store.ambientText)
                .font(.sora(13))
                .foregroundStyle(Color.inkSecondary)
            Button(action: openSettings) {
                GearIcon()
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.88))
            .padding(.trailing, -12)
            .accessibilityLabel("Indstillinger")
        }
        .font(.sora(13))
    }

    private func soundButton(_ kind: IconKind, on: Bool, pending: Bool, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StrokeIcon(kind: kind, slashed: !on)
                .foregroundStyle(on ? Color.inkSecondary : Color.iconOff)
                // Dimmed until the base confirms it has the target.
                .opacity(pending ? 0.45 : 1)
                .animation(.easeInOut(duration: 0.2), value: on)
                .animation(.easeInOut(duration: 0.3), value: pending)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .accessibilityLabel(label)
        .accessibilityValue(on ? (pending ? "Til, venter på basen" : "Til") : "Fra")
    }

    /// The pill under the icons, and a persistent low-battery line on the right.
    private var pillLine: some View {
        let visible = store.pill != nil && (store.target != nil || store.pill?.warning == true)
        return HStack(alignment: .top) {
            Text(lastPill.text)
                .font(.sora(12))
                .foregroundStyle(lastPill.warning ? Color.warning : Color.inkSecondary)
                .lineLimit(2)
                .frame(maxWidth: 230, alignment: .leading)
                .opacity(visible ? 1 : 0)
                .offset(y: visible ? 0 : -4)
                .animation(.easeOut(duration: 0.25), value: visible)
                .animation(.css(0.3, 1.4, 0.5, 1, 0.35), value: lastPill.id)
                .accessibilityHidden(!visible)
            Spacer(minLength: 8)
            if let low = store.lowBatteryText {
                Button(action: openSettings) {
                    Text(low)
                        .font(.sora(12))
                        .foregroundStyle(Color.warning)
                        .multilineTextAlignment(.trailing)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 24)
        .animation(.easeInOut(duration: 0.3), value: store.lowBatteryText)
    }

    // MARK: Ending a cook

    /// Offered when data has stopped: the moment the probe goes back in the base.
    private var endCookLink: some View {
        let shown = (store.phase == .stale || store.probeSilent) && store.alarm != .ringing
        return Button { confirmEnd = true } label: {
            Text("Afslut måling")
                .font(.sora(14, .semibold))
                .foregroundStyle(Color.inkSecondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .animation(.easeInOut(duration: 0.4), value: shown)
    }

    /// Says what the app does, not what the base will do: the app can't vouch for that.
    private var endCookSheet: some View {
        let connected = store.linkPhase == .connected
        return BottomSheet(isPresented: confirmEnd, topPadding: 28, onDismiss: { confirmEnd = false }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Afslut målingen?")
                    .font(.sora(22, .semibold))
                    .foregroundStyle(Color.ink)
                Text(!store.baseHasAlarm
                     ? "Appen fjerner målet."
                     : connected
                     ? "Appen fjerner målet og giver basen besked."
                     : "Appen fjerner målet og giver basen besked, næste gang den har forbindelse. Indtil da kan basen bippe, hvis den er tændt.")
                    .font(.sora(15))
                    .lineSpacing(22 - 15 * 1.26)
                    .foregroundStyle(Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button { confirmEnd = false } label: {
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
                        confirmEnd = false
                        store.endCook()
                    } label: {
                        Text("Afslut")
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

    // MARK: Shortcuts

    private var shortcuts: some View {
        HStack(spacing: 0) {
            ForEach(Array(store.shortcuts.enumerated()), id: \.element.id) { i, sc in
                if i > 0 { Spacer(minLength: 4) }
                ShortcutButton(label: store.unit.label(sc.celsius), name: sc.name,
                               selected: store.selectedShortcutIndex == i,
                               onTap: { store.tapShortcut(i) },
                               onLongPress: {
                                   if store.canEditShortcut(i) { editing = i } else { store.refuseTargetChange() }
                               })
            }
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

/// Round shortcut: tap sets or clears the target, a long press (0.5 s) edits it.
struct ShortcutButton: View {
    let label: String
    let name: String
    let selected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    @State private var pressed = false

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.sora(20, .semibold))
            Text(name)
                .font(.sora(11))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 64)
        }
        .foregroundStyle(selected ? Color.white : Color.ink)
        .frame(width: 76, height: 76)
        .background(Circle().fill(selected ? Color.ink : Color.ink.opacity(0)))
        .overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
        .contentShape(Circle())
        .animation(.easeInOut(duration: 0.3), value: selected)
        .scaleEffect(pressed ? 0.88 : 1)
        .animation(.press, value: pressed)
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.5, perform: onLongPress) { pressed = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(label)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Rediger genvej", onLongPress)
    }
}
