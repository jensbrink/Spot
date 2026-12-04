import SwiftUI

/// A white sheet sliding up from the bottom over a dimmed screen (edit shortcut, forget base).
struct BottomSheet<Content: View>: View {
    let isPresented: Bool
    var topPadding: CGFloat = 24
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.dim
                .ignoresSafeArea()
                .opacity(isPresented ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: isPresented)
                .onTapGesture(perform: onDismiss)
                .allowsHitTesting(isPresented)
                .accessibilityLabel("Luk")
                .accessibilityAddTraits(.isButton)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.horizontal, 24)
            .padding(.top, topPadding)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32)
                    .fill(Color.white)
                    .ignoresSafeArea(edges: .bottom)
            )
            .offset(y: isPresented ? 0 : 700)
            .animation(.sheet, value: isPresented)
            .accessibilityAddTraits(.isModal)
            .accessibilityHidden(!isPresented)
        }
    }
}

/// "Målet på 60° er nået" with "Stop lyd".
struct AlarmCard: View {
    let store: ThermoStore

    var body: some View {
        let ringing = store.alarm == .ringing
        let sounding = store.phoneSound || store.baseSound
        ZStack(alignment: .bottom) {
            Color(hex: Hex.text, opacity: 0.18)
                .ignoresSafeArea()
                .opacity(ringing ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: ringing)
                .allowsHitTesting(ringing)

            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    BlobShape()
                        .fill(Color.reachedRed)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.alarmTitle)
                            .font(.sora(20, .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(Color.ink)
                        Text(store.alarmSubtitle)
                            .font(.sora(14))
                            .foregroundStyle(Color.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                Button { store.stopAlarm() } label: {
                    Text(sounding ? "Stop lyd" : "OK")
                        .font(.sora(18, .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                        .background(Capsule().fill(Color.ink))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.96))
            }
            .padding(.top, 24)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .background(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: Color(hex: Hex.text, opacity: 0.2), radius: 17, y: 10)
            )
            .padding(12)
            .offset(y: ringing ? 0 : 400)
            .animation(.alarmCard, value: ringing)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityHidden(!ringing)
        }
        .ignoresSafeArea(edges: .bottom)
    }
}

/// "Rediger genvej": title, target with minus and plus, Annullér and Gem.
struct EditShortcutSheet: View {
    let store: ThermoStore
    @Binding var editing: Int?
    @State private var name = ""
    @State private var celsius: Double = 60
    @FocusState private var nameFocused: Bool

    var body: some View {
        BottomSheet(isPresented: editing != nil, onDismiss: close) {
            VStack(alignment: .leading, spacing: 20) {
                Text("REDIGER GENVEJ")
                    .font(.sora(12))
                    .tracking(12 * 0.18)
                    .foregroundStyle(Color.inkSecondary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Titel")
                        .font(.sora(12))
                        .foregroundStyle(Color.inkSecondary)
                    TextField("", text: $name)
                        .font(.sora(22, .semibold))
                        .foregroundStyle(Color.ink)
                        .tint(Color.ink)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .frame(height: 48)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.ink).frame(height: 1.5)
                        }
                        .onChange(of: name) { _, new in
                            if new.count > 14 { name = String(new.prefix(14)) }
                        }
                        .accessibilityLabel("Titel")
                }

                HStack {
                    Text("Mål")
                        .font(.sora(12))
                        .foregroundStyle(Color.inkSecondary)
                    Spacer()
                    HStack(spacing: 16) {
                        roundButton("−", label: "Én grad lavere") { step(-1) }
                        Text(store.unit.label(celsius))
                            .font(.sora(46, .semibold))
                            .tracking(-0.04 * 46)
                            .foregroundStyle(Color.ink)
                            .frame(width: 96)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        roundButton("+", label: "Én grad højere") { step(1) }
                    }
                }

                HStack(spacing: 12) {
                    Button(action: close) {
                        Text("Annullér")
                            .font(.sora(15))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    Button(action: save) {
                        Text("Gem")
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
        }
        .onChange(of: editing) { _, i in
            guard let i, store.shortcuts.indices.contains(i) else { return }
            name = store.shortcuts[i].name
            celsius = store.shortcuts[i].celsius
        }
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(symbol)
                .font(.sora(24))
                .foregroundStyle(Color.ink)
                .frame(width: 50, height: 50)
                .overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .accessibilityLabel(label)
    }

    private func step(_ dir: Double) {
        let next = store.unit.snap(celsius + dir * store.unit.stepC)
        celsius = min(100, max(0, next))
    }

    private func close() {
        nameFocused = false
        editing = nil
    }

    private func save() {
        if let i = editing { store.saveShortcut(i, name: name, celsius: celsius) }
        close()
    }
}
