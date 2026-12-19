import SwiftUI

@main
struct SoundEqualizerApp: App {
    @StateObject private var model = EQModel()
    @StateObject private var updater = UpdateChecker()

    init() {
        // Belt and braces with LSUIElement: never show a Dock icon, even when run outside the .app bundle.
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        // Menu-bar only: LSUIElement in Info.plist keeps Sound Equalizer out of the Dock and app switcher.
        MenuBarExtra {
            MenuView(model: model, updater: updater)
        } label: {
            Image(nsImage: model.isEnabled ? MenuBarIcon.enabled : MenuBarIcon.disabled)
                .accessibilityLabel(model.isEnabled ? "Sound Equalizer (on)" : "Sound Equalizer (off)")
                .onAppear { updater.checkIfDue() }
        }
        .menuBarExtraStyle(.window)
    }
}
