import SwiftUI

/// The three modes (first use, main screen, waiting screen) plus settings on top.
struct RootView: View {
    let store: ThermoStore
    let simulator: SimulatedBase?
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Group {
                switch store.route {
                case .main:
                    MainScreen(store: store, openSettings: openSettings)
                case .waiting:
                    WaitingView(store: store, openSettings: openSettings)
                case .setup:
                    if store.inSetup {
                        FirstStartView(store: store)
                    } else {
                        Color.bg.ignoresSafeArea()
                    }
                }
            }
            .transition(.opacity)

            if showSettings {
                SettingsView(store: store, simulator: simulator, close: closeSettings, findBase: findBase)
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: store.route)
        .onAppear(perform: updateIdleTimer)
        .onChange(of: store.keepAwake) { updateIdleTimer() }
        .onChange(of: store.route) { updateIdleTimer() }
    }

    private func openSettings() {
        withAnimation(.sheet) { showSettings = true }
    }

    private func closeSettings() {
        withAnimation(.sheet) { showSettings = false }
        // After "Glem base", going back leads to first start.
        if store.savedBase == nil && !store.inSetup { store.beginSetup() }
    }

    private func findBase() {
        withAnimation(.sheet) { showSettings = false }
        store.beginSetup()
    }

    /// "Hold skærmen tændt" applies while the thermometer is in use.
    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = store.keepAwake && store.route == .main
    }
}
